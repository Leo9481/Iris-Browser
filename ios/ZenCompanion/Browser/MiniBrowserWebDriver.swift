import SwiftUI
import WebKit

/// Website data for private pages: every private page has a store of its own,
/// so nothing it signs into reaches another page, private or not. A popup a
/// page opens shares its store, or a sign-in in the popup would never reach
/// the page that asked for it.
///
/// The stores live in memory only (`nonPersistent`): cookies, cache, site
/// data and sign-ins never touch the disk, and all of it is gone when the
/// page closes or the app ends. A private tab kept across a restart (Settings
/// → Pages & tabs → Keep private tabs) comes back with a fresh, empty store.
@MainActor
enum PrivateBrowsing {
    private static var stores: [UUID: WKWebsiteDataStore] = [:]
    private static var cookieWatchers: [UUID: PrivateCookieWatcher] = [:]
    private static var leftoversChecked = false

    static func dataStore(_ id: UUID) -> WKWebsiteDataStore {
        if let store = stores[id] { return store }
        let fresh = WKWebsiteDataStore.nonPersistent()
        // Through the browser VPN too, when it's on.
        BrowserVPN.shared.configure(fresh)
        stores[id] = fresh
        // Sites kept signed in: their cookies go in before the first page,
        // and changes to them are kept.
        let watcher = PrivateCookieWatcher(store: fresh)
        cookieWatchers[id] = watcher
        fresh.httpCookieStore.add(watcher)
        MainActor.assumeIsolated { PrivateSignIns.shared.prepare(fresh) }
        return fresh
    }

    /// The private stores in use, for the browser VPN.
    static var liveStores: [WKWebsiteDataStore] { Array(stores.values) }

    /// Earlier builds kept each private page's data in an on-disk store.
    /// Those are deleted, a moment after launch: asked while WebKit is still
    /// starting, it crashes.
    static func startUp() {
        guard !leftoversChecked else { return }
        leftoversChecked = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in
                Task { @MainActor in
                    for id in ids {
                        WKWebsiteDataStore.remove(forIdentifier: id) { _ in }
                    }
                }
            }
        }
    }

    /// No open page uses the store any more: everything in it goes.
    static func discard(_ id: UUID) {
        guard let store = stores.removeValue(forKey: id) else { return }
        if let watcher = cookieWatchers.removeValue(forKey: id) { store.httpCookieStore.remove(watcher) }
        // A last copy of the kept sign-ins first.
        Task { @MainActor in
            await PrivateSignIns.shared.storeWillClose(store)
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        }
    }
}

/// One page's WebKit side: builds its web view, feeds its model through KVO and
/// answers the navigation and UI delegates. It lives as long as the web view
/// and has no tie to the view hierarchy, so a page keeps running while another
/// one is on screen.
final class MiniBrowserWebDriver: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// Weak: the model owns this driver and its web view.
    private weak var model: MiniBrowserModel?
    private var progressObservation: NSKeyValueObservation?
    /// A page load (and its server redirects) is under way. Redirects while
    /// a page loads are part of reaching it, never blocked.
    private var navigationInFlight = false
    /// When the page on screen finished loading.
    private var pageFinishedAt: CFTimeInterval = 0
    private var loadingObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var forwardObservation: NSKeyValueObservation?
    private var themeColorObservation: NSKeyValueObservation?
    private var scrollObservation: NSKeyValueObservation?
    private var fullscreenObservation: NSKeyValueObservation?
    private var cameraObservation: NSKeyValueObservation?
    /// For re-basing the scroll origin after the chrome's clearance moves.
    private weak var webView: WKWebView?
    /// Last vertical offset, to read the scroll direction.
    private var lastScrollY: CGFloat = 0
    /// Downward travel since the last direction change. Hides the bar only
    /// after a committed scroll, not on the first jitter.
    private var scrollDownRun: CGFloat = 0
    /// The document the chrome last started over for, so one page resets once.
    private var currentDocumentURL: URL?
    /// Counts the documents the page colour was asked of, so an answer about an
    /// older page cannot paint the one on screen.
    private var pageGeneration = 0
    /// The pull-to-refresh's own limit: a load that never reports back cannot
    /// leave the spinner going.
    private var refreshDeadline: Task<Void, Never>?
    /// A colour read already waiting while the page scrolls: a header that
    /// scrolls away changes the colour at the top, but one read per pause is
    /// enough.
    private var colorReadPending = false

    init(model: MiniBrowserModel) {
        self.model = model
    }

    /// A new web view for [model], wired up and handed to it. A popup passes
    /// WebKit's own configuration, which ties the window to its opener.
    @MainActor
    @discardableResult
    static func attach(to model: MiniBrowserModel, configuration: WKWebViewConfiguration = WKWebViewConfiguration()) -> WKWebView {
        // A popup's configuration carries the opener's content controller. The
        // lists and scripts are swapped per site, so each page needs its own.
        configuration.userContentController = WKUserContentController()
        configuration.allowsInlineMediaPlayback = true
        configuration.applicationNameForUserAgent = BrowserNavigationPolicy.safariApplicationName(
            systemVersion: UIDevice.current.systemVersion
        )
        // A player's own fullscreen button then fills the screen, keeping the
        // site's own controls and extra buttons.
        configuration.preferences.isElementFullscreenEnabled = true
        // A popup already carries its opener's store, which must stay.
        if let id = model.privateDataID {
            let store = PrivateBrowsing.dataStore(id)
            if configuration.websiteDataStore !== store { configuration.websiteDataStore = store }
        }
        // Browser extensions (iOS 18.4 and later): normal pages, and private
        // ones only for extensions the reader allowed there.
        WebExtensions.configure(configuration, isPrivate: model.isPrivate)
        configuration.userContentController.addScriptMessageHandler(
            BrowserGeolocation.Handler(model: model),
            contentWorld: .page,
            name: BrowserGeolocation.handlerName
        )
        BrowserGeolocation.addScript(to: configuration.userContentController)
        // Text a translated page adds later, for the open translation session.
        configuration.userContentController.add(
            PageTranslationScript.Handler(model: model),
            contentWorld: PageTranslationScript.world,
            name: PageTranslationScript.handlerName
        )
        // Cosmetic filtering asks for each page's hiding rules.
        configuration.userContentController.addScriptMessageHandler(
            CosmeticFilter.Handler(model: model),
            contentWorld: CosmeticFilter.world,
            name: CosmeticFilter.handlerName
        )
        // The blocked count's reports. The lists and scripts themselves go on
        // per page, in `decidePolicyFor`.
        configuration.userContentController.add(
            BlockedResourceReport.Handler(model: model),
            contentWorld: BlockedResourceReport.world,
            name: BlockedResourceReport.handlerName
        )
        // A page restored from WebKit's back/forward cache answers none of the
        // load callbacks, so it reports its own `pageshow` instead.
        let driver = MiniBrowserWebDriver(model: model)
        configuration.userContentController.add(
            BrowserPageShow.Handler(driver: driver),
            name: BrowserPageShow.handlerName
        )
        BrowserPageShow.addScript(to: configuration.userContentController)
        // Real taps on links, which tell a tapped link's window from an ad's.
        configuration.userContentController.add(
            LinkTaps.Handler(model: model),
            contentWorld: LinkTaps.world,
            name: LinkTaps.handlerName
        )
        LinkTaps.addScript(to: configuration.userContentController)
        BackFlash.addScript(to: configuration.userContentController)
        BackgroundPlayback.addScript(to: configuration.userContentController)
        // YouTube's own player in fullscreen, not the system's.
        configuration.userContentController.add(
            YouTubeFullscreen.Handler(model: model),
            contentWorld: .page,
            name: YouTubeFullscreen.handlerName
        )
        YouTubeFullscreen.addScript(to: configuration.userContentController)
        // Z-Browser's own passkeys, and filling forms from its own store.
        configuration.userContentController.addScriptMessageHandler(
            PasskeyBridge.Handler(model: model),
            contentWorld: .page,
            name: PasskeyBridge.handlerName
        )
        configuration.userContentController.add(
            AutofillBridge.Handler(autofill: PageAutofill(model: model)),
            contentWorld: AutofillBridge.world,
            name: AutofillBridge.handlerName
        )
        MiniBrowserModel.addCredentialScripts(to: configuration.userContentController)
        // Videos and streams the page loads, for the menu's media sheet.
        configuration.userContentController.add(
            PageMedia.Handler(model: model),
            contentWorld: .defaultClient,
            name: PageMedia.handlerName
        )
        PageMedia.addScript(to: configuration.userContentController)
        // The cookie banner script for frames from another origin, which ask
        // for it (see `ConsentFrames`).
        configuration.userContentController.add(
            ConsentFrames.Handler(),
            contentWorld: ConsentFrames.world,
            name: ConsentFrames.handlerName
        )
        // Where a player loads from, on a site that skips the VPN.
        configuration.userContentController.add(
            VPNSkipHosts.Handler(model: model),
            contentWorld: .defaultClient,
            name: VPNSkipHosts.handlerName
        )
        // A call's sound for a screen recording, taken from inside the page.
        configuration.userContentController.add(
            PageSound.Handler(),
            contentWorld: PageSound.world,
            name: PageSound.handlerName
        )

        // Everything on the controller so far is Z-Browser's own; what WebKit
        // adds for browser extensions from here on is kept by later setups.
        ContentBlocker.shared.markOwnScripts(in: configuration.userContentController)
        let webView = MiniBrowserWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = driver
        webView.uiDelegate = driver
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        webView.isOpaque = false
        // Sites with a dark look show it in private pages, like the chrome.
        if model.isPrivate || WebsiteDarkMode.isEnabled { webView.overrideUserInterfaceStyle = .dark }
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear

        // No auto-insets and no scroll-view content inset: the page fills the
        // web view exactly, and the chrome is reserved through
        // `obscuredContentInsets` instead (see MiniBrowserWebView).
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.contentInset = .zero
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        webView.scrollView.scrollIndicatorInsets = .zero

        // Pulling down at the top reloads, with the system's own control. Its
        // tint follows the page's own colour, since the spinner sits on the
        // page and not on the app's chrome (see `MiniBrowserModel.setThemeColor`).
        let refresh = UIRefreshControl()
        refresh.tintColor = MiniBrowserRefresh.spinnerTint(pageIsDark: nil)
        refresh.accessibilityLabel = String(localized: "browser.reload")
        refresh.addTarget(driver, action: #selector(MiniBrowserWebDriver.refreshPulled(_:)), for: .valueChanged)
        webView.refreshControl = refresh

        driver.setupObservers(for: webView)
        model.adopt(webView, driver: driver)
        return webView
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        let url = navigationAction.request.url
        // "Open links in apps" on, and the window comes from the reader's tap
        // (a store's "open the game" button often opens one).
        let tappedForApp = AppLinks.opensApps && AppLinks.isTap(
            linkActivated: navigationAction.navigationType == .linkActivated,
            opensApps: true,
            sinceTouch: CACurrentMediaTime() - ((webView as? MiniBrowserWebView)?.lastTouchAt ?? 0)
        )
        if let url, !BrowserNavigationPolicy.loadsInWebView(url) {
            // A popup aimed at an app never opens it by itself (ads do this
            // to launch shopping apps): a notice offers it instead, unless
            // the reader tapped for it with the switch on.
            if tappedForApp {
                handOff(url)
            } else {
                MainActor.assumeIsolated { model?.offerAppLink(url) { [weak self] in self?.handOff(url) } }
            }
            return nil
        }
        // An ad by the filter lists: refused whatever opened it, a sized
        // window or a tapped link included (popunders use both).
        if let url, MainActor.assumeIsolated({
            ContentBlocker.shared.blocksPopup(url, openerHost: webView.url?.host)
        }) {
            MainActor.assumeIsolated { model?.showBlockedNavigation(to: url, popup: true) }
            return nil
        }
        let isWeb = ["http", "https"].contains(url?.scheme?.lowercased() ?? "")
        let sized = MainActor.assumeIsolated {
            PopupBlocking.isSignInSize(
                width: windowFeatures.width?.doubleValue,
                height: windowFeatures.height?.doubleValue,
                screen: webView.window?.bounds.size ?? webView.bounds.size
            )
        }
        // A link the reader really tapped, one that shows: WebKit calls a
        // link a script clicks during a tap "activated" too, and that is how
        // many ads open their windows.
        let linkTapped = navigationAction.navigationType == .linkActivated && url.map { url in
            MainActor.assumeIsolated { LinkTaps.isTappedLink(url, taps: model?.linkTaps ?? []) }
        } ?? false
        let blocking = MainActor.assumeIsolated { model?.adBlockingApplies ?? true }
        if let url, blocking, PopupBlocking.blocksPopup(linkTapped: linkTapped, from: webView.url, to: url, sized: sized) {
            if tappedForApp, isWeb {
                // "Open links in apps" on and a tap just before (a store's
                // "open the game" button): an app that claims the address
                // opens, and anything else stays blocked like any popup.
                MainActor.assumeIsolated {
                    UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] opened in
                        guard !opened else { return }
                        MainActor.assumeIsolated { self?.model?.showBlockedNavigation(to: url, popup: true) }
                    }
                }
            } else {
                MainActor.assumeIsolated { model?.showBlockedNavigation(to: url, popup: true) }
            }
            return nil
        }
        // A web address an app may claim, from the reader's tap with "Open
        // links in apps" on, that the rules above let open: the page still
        // gets its window, and if an app takes the address the window
        // closes again. Taking the window away instead left the page with
        // nothing from `window.open` ("your browser blocked the sign-in
        // window"), and a tab of its own couldn't hand a sign-in back or
        // close itself.
        let forApp = tappedForApp && isWeb
        // A script's window: not a tapped link, not sized like a sign-in,
        // not to a sign-in page. One that opens blank is sent somewhere
        // later, and its first page is checked when it comes.
        let scriptWindow = blocking && !linkTapped && !sized && !(url.map(PopupBlocking.isSignInPage) ?? false)
        let opensBlank = scriptWindow
            && (url == nil || url?.absoluteString.isEmpty == true || url?.absoluteString == "about:blank")
        return MainActor.assumeIsolated {
            if let model, let host = model.host {
                if scriptWindow { model.scriptWindowOpenedAt = CACurrentMediaTime() }
                // A real window: the page keeps its `window.opener`, and a
                // blank popup can still be given its address afterwards.
                let popup = host.openPopup(from: model, url: url, configuration: configuration)
                if opensBlank, let popupModel = (popup?.uiDelegate as? MiniBrowserWebDriver)?.model {
                    popupModel.popupOpenedBlank = true
                }
                if forApp, let url, let popup {
                    UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak popup] opened in
                        guard opened else { return }
                        MainActor.assumeIsolated {
                            guard let popupModel = (popup?.uiDelegate as? MiniBrowserWebDriver)?.model else { return }
                            popupModel.host?.pageRequestedClose(popupModel)
                        }
                    }
                }
                return popup
            }
            if let sameTab = BrowserNavigationPolicy.sameTabURL(url) {
                webView.load(URLRequest(url: sameTab))
            }
            return nil
        }
    }

    /// `window.close()`: the page that opened the window asks for it back.
    func webViewDidClose(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            guard let model else { return }
            model.host?.pageRequestedClose(model)
        }
    }

    /// Long press on a link. The system's own actions stay; a web link gains
    /// the one action only this browser can offer.
    func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
    ) {
        guard let url = BrowserNavigationPolicy.sameTabURL(elementInfo.linkURL), model?.host != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggested in
            let open = UIAction(
                title: String(localized: "browser.open_in_new_page"),
                image: UIImage(systemName: "plus.square.on.square")
            ) { _ in
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    model.host?.openInNewPage(url, from: model)
                }
            }
            // Pages never open apps by themselves (see `decidePolicyFor`), so
            // the reader can ask for the app here: iOS opens the link only in
            // an app that claims it.
            var actions = [open]
            if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                actions.append(UIAction(
                    title: String(localized: "Open in App"),
                    image: UIImage(systemName: "arrow.up.forward.app")
                ) { _ in
                    UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
                        guard !opened else { return }
                        MainActor.assumeIsolated { self?.model?.showNotice(String(localized: "No app opens this link"), symbol: "arrow.up.forward.app") }
                    }
                })
            }
            return UIMenu(children: actions + suggested)
        })
    }

    // MARK: - What a page asks of the reader

    /// The browser's question comes first. Granting here is what lets WebKit
    /// raise the system's camera or microphone dialog.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let kinds: [SitePermission] = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        case .cameraAndMicrophone: [.camera, .microphone]
        @unknown default: []
        }
        MainActor.assumeIsolated {
            guard let model, !kinds.isEmpty else {
                decisionHandler(.deny)
                return
            }
            model.requestPermission(kinds, host: origin.host) { granted in
                decisionHandler(granted ? .grant : .deny)
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        MainActor.assumeIsolated {
            guard let model else {
                completionHandler()
                return
            }
            let answer = DialogAnswer<Void>(fallback: (), completionHandler)
            model.present(.alert(host: frame.securityOrigin.host, message: message, answer))
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated {
            guard let model else {
                completionHandler(false)
                return
            }
            let answer = DialogAnswer<Bool>(fallback: false, completionHandler)
            model.present(.confirm(host: frame.securityOrigin.host, message: message, answer))
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        MainActor.assumeIsolated {
            guard let model else {
                completionHandler(nil)
                return
            }
            let answer = DialogAnswer<String?>(fallback: nil, completionHandler)
            model.present(.prompt(
                host: frame.securityOrigin.host,
                message: prompt,
                defaultText: defaultText ?? "",
                answer
            ))
        }
    }

    /// HTTP login, as on a router's page. Other challenges, certificates
    /// among them, keep WebKit's own handling.
    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        let asksForLogin = method == NSURLAuthenticationMethodHTTPBasic
            || method == NSURLAuthenticationMethodHTTPDigest
            || method == NSURLAuthenticationMethodNTLM
        MainActor.assumeIsolated {
            guard asksForLogin, let model else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let answer = DialogAnswer<BrowserLogin?>(fallback: nil) { login in
                guard let login else {
                    // The server's own 401 page stays, as in Safari.
                    completionHandler(.rejectProtectionSpace, nil)
                    return
                }
                let credential = URLCredential(user: login.user, password: login.password, persistence: .forSession)
                completionHandler(.useCredential, credential)
            }
            model.present(.login(
                host: challenge.protectionSpace.host,
                failedBefore: challenge.previousFailureCount > 0,
                answer
            ))
        }
    }

    // MARK: - Downloads

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")
        let downloads = BrowserDownloadPolicy.shouldDownload(
            isMainFrame: navigationResponse.isForMainFrame,
            canShowMIMEType: navigationResponse.canShowMIMEType,
            contentDisposition: disposition
        )
        decisionHandler(downloads ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        startDownload(download, in: webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        startDownload(download, in: webView)
    }

    private func startDownload(_ download: WKDownload, in webView: WKWebView) {
        MainActor.assumeIsolated {
            // A link that opened a window only for its file leaves nothing to
            // show. The window closes once the file's question is answered, so
            // the reader still sees that question on the page that asked it.
            let closesPage = webView.url == nil && !webView.canGoBack
            BrowserDownloads.shared.adopt(
                download,
                from: model,
                closingPageWhenAnswered: closesPage
            )
        }
    }

    /// Offers a link to the app that owns its scheme. When nothing takes it
    /// the page stays where it is and the toast says why - silently doing
    /// nothing reads like a broken browser.
    /// WebKit's "allow, but don't try to open an app for it" (Firefox for iOS
    /// uses the same value). Not in the public enum; falls back to allow.
    private static let opensWithoutAsking: Set<String> = ["mailto", "tel", "sms", "facetime", "facetime-audio"]

    private static let allowWithoutAppLink =
        WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow

    private func handOff(_ url: URL) {
        ExternalBrowser.open(url) { [weak self] opened in
            guard !opened else { return }
            DispatchQueue.main.async {
                self?.model?.showNotice(String(localized: "browser.link_unavailable"))
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.preferredContentMode = (model?.requestsDesktopSite ?? false) ? .desktop : .mobile
        // A private page waits for its kept sign-ins, so it loads signed in.
        let store = webView.configuration.websiteDataStore
        if navigationAction.targetFrame?.isMainFrame ?? true,
           !store.isPersistent,
           !MainActor.assumeIsolated({ PrivateSignIns.shared.isReady(store) }) {
            Task { @MainActor [weak self] in
                await PrivateSignIns.shared.waitUntilReady(store)
                guard let self else {
                    decisionHandler(.allow, preferences)
                    return
                }
                self.webView(webView, decidePolicyFor: navigationAction, preferences: preferences, decisionHandler: decisionHandler)
            }
            return
        }
        // `<a download>`, `blob:` files included.
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        // A popup still on its way to its first page: sent to an ad (often
        // after opening blank), it closes instead.
        if navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url,
           let model, let opener = MainActor.assumeIsolated({ model.popupOpenerHost }),
           MainActor.assumeIsolated({ ContentBlocker.shared.blocksPopup(url, openerHost: opener.isEmpty ? nil : opener) }) {
            decisionHandler(.cancel, preferences)
            MainActor.assumeIsolated { model.host?.popupWasBlocked(model, url: url) }
            return
        }
        // A script's window that opened blank: its first page gets the rule
        // a window that opens with its address gets, off the opener's site.
        if navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url,
           let model, MainActor.assumeIsolated({ model.popupOpenedBlank }),
           let opener = MainActor.assumeIsolated({ model.popupOpenerHost }), !opener.isEmpty,
           PopupBlocking.blocksPopup(linkTapped: false, from: URL(string: "https://\(opener)/"), to: url, sized: false) {
            decisionHandler(.cancel, preferences)
            MainActor.assumeIsolated { model.host?.popupWasBlocked(model, url: url) }
            return
        }
        if navigationAction.targetFrame?.isMainFrame ?? true,
           navigationAction.navigationType == .other,
           let url = navigationAction.request.url,
           BrowserNavigationPolicy.loadsInWebView(url),
           MainActor.assumeIsolated({ model?.adBlockingApplies ?? true }),
           PopupBlocking.blocksRedirect(
               from: webView.url,
               to: url,
               returning: webView.backForwardList.backList.contains {
                   $0.url.host.map { BlockList.isSameSite($0, url.host ?? "") } ?? false
               },
               inWindow: MainActor.assumeIsolated { model?.isPageWindow ?? false },
               navigationInFlight: navigationInFlight,
               pageFinishedAt: pageFinishedAt,
               lastTouchAt: (webView as? MiniBrowserWebView)?.lastTouchAt ?? 0,
               appLoadAt: MainActor.assumeIsolated { model?.appLoadAt ?? 0 },
               afterScriptWindow: CACurrentMediaTime() - MainActor.assumeIsolated { model?.scriptWindowOpenedAt ?? 0 }
                   < PopupBlocking.tabUnderTime
           ) {
            MainActor.assumeIsolated { model?.showBlockedNavigation(to: url, popup: false) }
            decisionHandler(.cancel, preferences)
            return
        }
        // A userscript (Greasy Fork's Install button): offered for install
        // instead of shown as text, unless the reader asked to see the code.
        // Only after a tap: a page can't put the offer up by itself.
        if navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url,
           UserScriptLinks.isInstallLink(url),
           navigationAction.navigationType == .linkActivated
            || CACurrentMediaTime() - ((webView as? MiniBrowserWebView)?.lastTouchAt ?? 0) < 1.5,
           let model,
           MainActor.assumeIsolated({ model.userScriptShownAsCode != url }) {
            decisionHandler(.cancel, preferences)
            MainActor.assumeIsolated { model.offerUserScript(at: url) }
            return
        }
        if navigationAction.targetFrame?.isMainFrame ?? true,
           let url = navigationAction.request.url,
           BrowserNavigationPolicy.loadsInWebView(url) {
            // Before the page starts loading, so its first requests already
            // see the site's lists and the cookie banner script.
            MainActor.assumeIsolated { model?.prepareBlocking(for: url) }
        }
        let opensApps = AppLinks.opensApps
        guard let url = navigationAction.request.url, !BrowserNavigationPolicy.loadsInWebView(url) else {
            // Off: a web address always loads here, even when an installed
            // app claims it (a universal link): an ad under the finger looks
            // just like a link the reader meant, so pages never open apps.
            // On: WebKit opens the app, and only for a navigation the reader
            // started with a tap, never for a page's own redirect.
            decisionHandler(opensApps ? .allow : Self.allowWithoutAppLink, preferences)
            return
        }
        // A link to another app: only from a tap in the main frame. Off, it
        // asks with the small notice, which can be ignored; on, it opens, and
        // a button's script counts as a tap right after a touch. Mail, phone
        // and messages open at once; ads don't use them.
        let sinceTouch = CACurrentMediaTime() - ((webView as? MiniBrowserWebView)?.lastTouchAt ?? 0)
        if BrowserNavigationPolicy.opensExternally(
            userTapped: AppLinks.isTap(
                linkActivated: navigationAction.navigationType == .linkActivated,
                opensApps: opensApps,
                sinceTouch: sinceTouch
            ),
            isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true
        ) {
            if opensApps || Self.opensWithoutAsking.contains(url.scheme?.lowercased() ?? "") {
                handOff(url)
            } else {
                MainActor.assumeIsolated { model?.offerAppLink(url) { [weak self] in self?.handOff(url) } }
            }
        }
        decisionHandler(.cancel, preferences)
    }

    func setupObservers(for webView: WKWebView) {
        self.webView = webView
        if let miniWebView = webView as? MiniBrowserWebView {
            miniWebView.clearanceDidSettle = { [weak self] in
                self?.rebaseScrollOrigin()
            }
            miniWebView.refreshWasEnded = { [weak self] in
                self?.rebaseAfterRefreshEnds()
            }
        }

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                self?.model?.estimatedProgress = wv.estimatedProgress
            }
        }

        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                self?.model?.isLoading = wv.isLoading
            }
        }

        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                // A step back or forward, or a fresh load, is a new document
                // for the chrome even when WebKit answers it from its cache.
                self?.startOver(for: wv.url)
                self?.model?.updateCurrentURL(wv.url)
            }
        }

        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                self?.model?.adoptPageTitle(wv.title ?? "")
            }
        }

        backObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                self?.model?.canGoBack = wv.canGoBack
            }
        }

        forwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
            DispatchQueue.main.async {
                self?.model?.canGoForward = wv.canGoForward
            }
        }

        if #available(iOS 15.0, *) {
            // The tag's own colour is not used, as in Safari: a change to it
            // only says the page may look different now.
            themeColorObservation = webView.observe(\.themeColor, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.readPageColor()
                }
            }
        }

        // The camera in use, for the back flash.
        cameraObservation = webView.observe(\.cameraCaptureState, options: [.new]) { [weak self] wv, _ in
            let active = wv.cameraCaptureState == .active
            DispatchQueue.main.async {
                self?.model?.isUsingCamera = active
            }
        }

        // A page in fullscreen may turn sideways on an iPhone (see
        // `PageFullscreenOrientation`). Wait until WebKit finishes entering
        // or exiting fullscreen before rotating the scene, so its transition
        // transform doesn't get caught mid-flight between portrait and landscape.
        fullscreenObservation = webView.observe(\.fullscreenState, options: [.new]) { webView, _ in
            let state = webView.fullscreenState
            DispatchQueue.main.async { [weak webView] in
                switch state {
                case .inFullscreen:
                    PageFullscreenOrientation.shared.fullscreenChanged(true)
                case .notInFullscreen:
                    // Back from WebKit's fullscreen: the page holder lays it out
                    // again (it leaves the page alone while WebKit has it).
                    webView?.superview?.setNeedsLayout()
                    PageFullscreenOrientation.shared.fullscreenChanged(false)
                case .enteringFullscreen, .exitingFullscreen:
                    break
                @unknown default:
                    break
                }
            }
        }

        // KVO, not `scrollView.delegate`: WebKit owns that delegate and
        // replacing it breaks its own scrolling.
        scrollObservation = webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self, weak webView] scrollView, _ in
            // Reserving or releasing the chrome's space moves the offset
            // without a finger. Those moves must not drive the bar.
            guard (webView as? MiniBrowserWebView)?.scrollClearanceIsChanging != true else { return }
            let y = scrollView.contentOffset.y
            let viewport = scrollView.bounds.height
            let content = scrollView.contentSize.height
            // Read here: the drag has ended by the time the hop below runs.
            let byReader = MiniBrowserBarScroll.isReaderScroll(
                isDragging: scrollView.isDragging,
                isDecelerating: scrollView.isDecelerating
            )
            DispatchQueue.main.async {
                self?.updateBarVisibility(
                    scrollY: y,
                    viewport: viewport,
                    contentHeight: content,
                    isUserDriven: byReader
                )
                self?.scheduleScrollColorRead()
            }
        }
    }

    /// Pushes the chrome's height into the page's layout viewport.
    func applyBottomClearance(_ clearance: CGFloat, to webView: WKWebView) {
        (webView as? MiniBrowserWebView)?.setBottomClearance(clearance)
    }

    /// The clearance change may have clamped the offset. Take whatever the
    /// page sits at now as the baseline, so the clamp is not read as the
    /// user scrolling up (which would bring the bar straight back).
    private func rebaseScrollOrigin() {
        guard let scrollView = webView?.scrollView else { return }
        lastScrollY = scrollView.contentOffset.y
        scrollDownRun = 0
    }

    // MARK: - Pull to refresh

    /// The reader pulled the page down at its top.
    @objc private func refreshPulled(_ sender: UIRefreshControl) {
        MainActor.assumeIsolated {
            guard let model else {
                sender.endRefreshing()
                return
            }
            // A pull starts at the top: the page is reloaded from there.
            model.reload(fromTop: true)
            startRefreshDeadline()
        }
    }

    /// The spinner ends with the load, and at the latest after ten seconds.
    private func startRefreshDeadline() {
        refreshDeadline?.cancel()
        refreshDeadline = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.finishRefresh()
        }
    }

    /// Ends the pull's spinner. The control's own collapse moves the scroll
    /// offset without a finger, so the bar's origin follows where it settles
    /// instead of reading the change as a scroll.
    private func finishRefresh() {
        refreshDeadline?.cancel()
        refreshDeadline = nil
        guard let control = (webView as? MiniBrowserWebView)?.refreshControl,
              control.isRefreshing else { return }
        control.endRefreshing()
        rebaseAfterRefreshEnds()
    }

    /// The control is still animating its inset away; its offset move is not
    /// the reader scrolling.
    private func rebaseAfterRefreshEnds() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.rebaseScrollOrigin()
        }
    }

    /// Tucks the bottom bar away once the page has scrolled down and
    /// brings it back as soon as the page scrolls up again. A short page,
    /// or the very top of a long one, always keeps the bar. The rule itself
    /// lives in `MiniBrowserBarScroll`; a move without a finger only becomes
    /// the new baseline.
    private func updateBarVisibility(scrollY: CGFloat, viewport: CGFloat, contentHeight: CGFloat, isUserDriven: Bool) {
        let delta = scrollY - lastScrollY
        let (decision, downRun) = MiniBrowserBarScroll.decision(
            delta: delta,
            scrollY: scrollY,
            viewportHeight: viewport,
            contentHeight: contentHeight,
            downRun: scrollDownRun,
            isUserDriven: isUserDriven
        )
        lastScrollY = scrollY
        scrollDownRun = downRun
        switch decision {
        case .keep: break
        case .show: model?.setScrollHidesBar(false)
        case .hide: model?.setScrollHidesBar(true)
        }
    }

    // MARK: - A page coming on screen

    /// The chrome starts over for the page [url] names: the bar is in place,
    /// the page's own offset is the scroll baseline, and its colour is read
    /// again. A back or a forward may put a page on screen with none of the
    /// load callbacks that used to carry this, so every signal lands here.
    private func startOver(for url: URL?) {
        // One document resets once, however many signals announce it.
        guard !PageTitle.sameDocument(url, currentDocumentURL) else { return }
        currentDocumentURL = url
        pageGeneration += 1
        lastScrollY = webView?.scrollView.contentOffset.y ?? 0
        scrollDownRun = 0
        model?.setScrollHidesBar(false)
        // The answer replaces the previous page's colour, with the default
        // when this page has none. Not cleared first: a page that keeps its
        // address (a script changing the URL) would flash the default. Asked
        // again a moment later: on a step back the address changes before the
        // restored page is the one that answers scripts.
        readPageColor()
        let generation = pageGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, generation == self.pageGeneration else { return }
            self.readPageColor()
        }
    }

    /// A page came back from the back/forward cache: its address is already
    /// known, so the reset is taken even though the URL did not change. A
    /// first show is left to the load callbacks.
    func pageShownAgain(persisted: Bool) {
        guard persisted else { return }
        currentDocumentURL = nil
        startOver(for: webView?.url)
    }

    /// The colour at the top of the page may change as it scrolls, when a
    /// header scrolls away or a sticky one takes its place.
    private func scheduleScrollColorRead() {
        guard !colorReadPending else { return }
        colorReadPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.colorReadPending = false
            self.readPageColor()
        }
    }

    /// The colour the page shows at its top edge, as Safari tints its bar.
    /// Every answer is checked against the document it was asked of: an older
    /// page answering late must not paint the page the reader is on now.
    private func readPageColor() {
        guard let webView else { return }
        let generation = pageGeneration
        let url = webView.url
        webView.evaluateJavaScript(Self.pageColorScript) { [weak self] result, _ in
            guard let self else { return }
            DispatchQueue.main.async {
                guard generation == self.pageGeneration,
                      PageTitle.sameDocument(url, self.webView?.url) else { return }
                self.model?.updateThemeColor(from: result as? String)
            }
        }
        webView.evaluateJavaScript(Self.pageSideColorScript) { [weak self] result, _ in
            guard let self else { return }
            DispatchQueue.main.async {
                guard generation == self.pageGeneration,
                      PageTitle.sameDocument(url, self.webView?.url) else { return }
                self.model?.updateSideColor(from: result as? String)
            }
        }
    }

    /// The colour along the page's left and right edges, for the strips
    /// beside it when the phone is sideways and the page keeps clear of the
    /// Dynamic Island. Safari fills them with what the page shows at its
    /// sides, which is often not the colour at its top. Three heights on
    /// each side, each walking up to the first solid background; the colour
    /// seen most wins, else the body's or the document's own.
    static let pageSideColorScript = """
    (function() {
        var pixel = document.createElement('canvas');
        pixel.width = 1;
        pixel.height = 1;
        var ctx = pixel.getContext('2d', { willReadFrequently: true });
        function solid(c) {
            if (!c || !ctx) return null;
            ctx.clearRect(0, 0, 1, 1);
            ctx.fillStyle = 'rgba(0, 0, 0, 0)';
            ctx.fillStyle = c;
            ctx.fillRect(0, 0, 1, 1);
            var d = ctx.getImageData(0, 0, 1, 1).data;
            if (d[3] < 230) return null;
            return 'rgb(' + d[0] + ', ' + d[1] + ', ' + d[2] + ')';
        }
        function backgroundOf(el) {
            for (; el && el.nodeType === 1; el = el.parentElement) {
                var c = solid(window.getComputedStyle(el).backgroundColor);
                if (c) return c;
            }
            return null;
        }
        if (!document.body) return null;
        var w = window.innerWidth, h = window.innerHeight;
        var points = [[1, h * 0.3], [1, h * 0.5], [1, h * 0.7],
                      [w - 2, h * 0.3], [w - 2, h * 0.5], [w - 2, h * 0.7]];
        var seen = {}, best = null;
        for (var i = 0; i < points.length; i++) {
            var c = backgroundOf(document.elementFromPoint(points[i][0], points[i][1]));
            if (!c) continue;
            seen[c] = (seen[c] || 0) + 1;
            if (!best || seen[c] > seen[best]) best = c;
        }
        return best
            || solid(window.getComputedStyle(document.body).backgroundColor)
            || solid(window.getComputedStyle(document.documentElement).backgroundColor);
    })()
    """

    /// The colour at the page's top edge, the way Safari picks its tint:
    /// `theme-color` is ignored, since a site's brand colour often has nothing
    /// to do with what the page shows. Three points along the top edge are
    /// sampled, each walking up to the first element with a solid background;
    /// when two agree, that is the colour. Otherwise the body's or the
    /// document's own background, else the page's canvas colour, which
    /// follows its own `color-scheme`. Every CSS colour form is read through a
    /// one-pixel canvas. Nil while the page is still loading.
    ///
    /// Android port: `PAGE_COLOR_SCRIPT` in `ui/screens/MiniBrowserWebView.kt`.
    static let pageColorScript = """
    (function() {
        var pixel = document.createElement('canvas');
        pixel.width = 1;
        pixel.height = 1;
        var ctx = pixel.getContext('2d', { willReadFrequently: true });
        function solid(c) {
            if (!c || !ctx) return null;
            ctx.clearRect(0, 0, 1, 1);
            ctx.fillStyle = 'rgba(0, 0, 0, 0)';
            ctx.fillStyle = c;
            ctx.fillRect(0, 0, 1, 1);
            var d = ctx.getImageData(0, 0, 1, 1).data;
            if (d[3] < 230) return null;
            return 'rgb(' + d[0] + ', ' + d[1] + ', ' + d[2] + ')';
        }
        function backgroundOf(el) {
            for (; el && el.nodeType === 1; el = el.parentElement) {
                var c = solid(window.getComputedStyle(el).backgroundColor);
                if (c) return c;
            }
            return null;
        }
        if (!document.body) return null;
        var w = window.innerWidth;
        var xs = [w * 0.1, w * 0.5, w * 0.9];
        var seen = {};
        for (var i = 0; i < xs.length; i++) {
            var c = backgroundOf(document.elementFromPoint(xs[i], 1));
            if (c) {
                seen[c] = (seen[c] || 0) + 1;
                if (seen[c] >= 2) return c;
            }
        }
        var page = solid(window.getComputedStyle(document.body).backgroundColor)
            || solid(window.getComputedStyle(document.documentElement).backgroundColor);
        if (page) return page;
        if (document.readyState === 'loading') return null;
        var probe = document.createElement('zc-canvas-probe');
        probe.style.cssText = 'position:absolute!important;width:0!important;height:0!important;'
            + 'background:none!important;background-color:Canvas!important';
        document.documentElement.appendChild(probe);
        var canvas = solid(window.getComputedStyle(probe).backgroundColor);
        probe.remove();
        return canvas;
    })()
    """

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationInFlight = true
        DispatchQueue.main.async {
            self.model?.isLoading = true
        }
        // A new document starts at the top: drop the previous page's
        // scroll history so the bar's first decision is not carried over.
        lastScrollY = 0
        scrollDownRun = 0
        // A page that cannot scroll - an error page, a dead link - must not
        // leave the chrome tucked away with no way to bring it back.
        DispatchQueue.main.async {
            self.model?.setScrollHidesBar(false)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // A popup's first web page is on screen: from here it's a page like
        // any other. A blank window it opened with doesn't count.
        if let scheme = webView.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            MainActor.assumeIsolated {
                model?.popupOpenerHost = nil
                model?.popupOpenedBlank = false
            }
        }
        // A new document has no player in fullscreen, and no passkey request
        // of the old one waiting in the keyboard bar.
        MainActor.assumeIsolated {
            if model?.videoFullscreen == true { model?.videoFullscreen = false }
            // A new document starts its own list of media.
            if model?.pageMedia.isEmpty == false { model?.pageMedia = [] }
            if let model { PasskeyAuthenticator.shared.pageChanged(in: model) }
        }
        // A committed document is on screen: the chrome starts over for it,
        // even when it is the previous page coming back. Every commit counts
        // as a new document for the colour, so a reload of the same address
        // cannot take the previous document's late answer.
        pageGeneration += 1
        startOver(for: webView.url)
        DispatchQueue.main.async {
            self.model?.pageDidCommit()
            // A new document starts at 100%: this lands before the page is
            // painted, so the zoom never jumps in front of the reader.
            self.model?.applyPageZoom(force: true)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationInFlight = false
        pageFinishedAt = CACurrentMediaTime()
        // The reloaded document is laid out, but WebKit may still settle the
        // offset against the chrome's clearance; put the reader back after it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.model?.restoreScrollAfterReload()
        }
        // The document the reader sees is settled: read its colour once more,
        // since a page can set its theme after its first paint.
        startOver(for: webView.url)
        readPageColor()
        DispatchQueue.main.async {
            self.model?.isLoading = false
            self.finishRefresh()
            self.model?.updateCurrentURL(webView.url)
            if let model = self.model { model.host?.pageDidFinishLoading(model) }
            WebExtensions.pageLoaded(webView)
            self.model?.checkRaindrop()
            self.model?.adoptPageTitle(webView.title ?? "")
            self.model?.recordVisit()
            // Settings → Translation → Translate automatically.
            self.model?.translateAutomaticallyIfNeeded()
            // A page whose own scripts rewrote the root style gets the
            // zoom back once it has settled.
            self.model?.applyPageZoom(force: true)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationInFlight = false
        DispatchQueue.main.async {
            self.model?.isLoading = false
            self.finishRefresh()
            // The page may now be an error page that cannot scroll.
            self.model?.setScrollHidesBar(false)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationInFlight = false
        DispatchQueue.main.async {
            self.model?.isLoading = false
            self.finishRefresh()
            self.model?.setScrollHidesBar(false)
            self.model?.loadDidFail(error)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        DispatchQueue.main.async {
            self.model?.isLoading = false
            self.finishRefresh()
            guard let model = self.model else { return }
            // A page out of sight just reloads when it comes back.
            if model.host?.pageProcessDidTerminate(model) != true {
                model.webContentProcessDidTerminate()
            }
        }
    }
}

/// The page script behind WebKit's back/forward cache, and its handler.
///
/// A page taken from the cache is put back with its scroll position and its
/// old theme colour, and WebKit runs none of the callbacks a load would. The
/// page says so itself instead, so the chrome can start over for it.
enum BrowserPageShow {
    static let handlerName = "zenPageShow"

    static func addScript(to controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
    }

    static let script = """
    (function () {
      if (window.__zenPageShow) return;
      window.__zenPageShow = true;
      window.addEventListener('pageshow', function (event) {
        try {
          window.webkit.messageHandlers.\(handlerName).postMessage({ persisted: event.persisted });
        } catch (e) {}
      });
    })();
    """

    /// Weak to the driver, which owns the web view holding this handler.
    final class Handler: NSObject, WKScriptMessageHandler {
        private weak var driver: MiniBrowserWebDriver?

        init(driver: MiniBrowserWebDriver) {
            self.driver = driver
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            let persisted = (message.body as? [String: Any])?["persisted"] as? Bool ?? false
            MainActor.assumeIsolated {
                driver?.pageShownAgain(persisted: persisted)
            }
        }
    }
}
