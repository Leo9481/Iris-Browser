import Observation
import SwiftUI
import UIKit
import WebKit

/// The rest of the app's way in: each call does nothing before iOS 18.4,
/// and nothing before an extension is installed.
@MainActor
enum WebExtensions {
    static var isSupported: Bool {
        if #available(iOS 18.4, *) { return true }
        return false
    }

    /// Hooks the extensions into a new page's web view. Private pages get
    /// them only when one is allowed there.
    static func configure(_ configuration: WKWebViewConfiguration, isPrivate: Bool) {
        if #available(iOS 18.4, *) {
            WebExtensionHost.shared.configure(configuration, isPrivate: isPrivate)
        }
    }

    static func pageOpened(_ page: OpenPage) {
        if #available(iOS 18.4, *) { WebExtensionHost.running?.pageOpened(page) }
    }

    static func pageClosed(_ page: OpenPage) {
        if #available(iOS 18.4, *) { WebExtensionHost.running?.pageClosed(page) }
    }

    static func pageActivated(_ page: OpenPage, previous: OpenPage?) {
        if #available(iOS 18.4, *) { WebExtensionHost.running?.pageActivated(page, previous: previous) }
    }

    static func pageChanged(_ page: OpenPage) {
        if #available(iOS 18.4, *) { WebExtensionHost.running?.pageChanged(page) }
    }

    static func pageLoaded(_ webView: WKWebView) {
        if #available(iOS 18.4, *) { WebExtensionHost.running?.pageLoaded(webView) }
    }
}

/// What the extension screens and the ☰ menu redraw from.
@MainActor
@Observable
final class WebExtensionState {
    /// Goes up when an extension's button changes (badge, title, icon).
    var actionRevision = 0
    /// The extensions loaded into WebKit right now.
    var loaded: Set<UUID> = []
    /// Why an extension didn't load, by extension.
    var loadErrors: [UUID: String] = [:]
}

/// A line of an extension's error log.
struct ExtensionErrorEntry: Identifiable, Equatable {
    let id: Int
    let time: Date?
    /// Where it happened: `background`, a page of the extension, or WebKit.
    let place: String
    let message: String
}

/// An extension's error log as its page in Settings shows it.
enum ExtensionErrorLog: Equatable {
    case entries([ExtensionErrorEntry])
    /// Installed before the compatibility layer: nothing records its errors.
    case notRecorded
    /// Turned off, or its log didn't open in time.
    case unavailable
}

/// The last error log read in full, per extension, so it survives a quit
/// and still shows while the extension's pages don't answer.
enum SavedExtensionLog {
    private struct Line: Codable {
        let time: Date?
        let place: String
        let message: String
    }
    private struct Copy: Codable {
        let savedAt: Date
        let lines: [Line]
    }

    private static func key(_ id: UUID) -> String { "extensionErrorLog.\(id.uuidString)" }

    static func save(_ entries: [ExtensionErrorEntry], for id: UUID) {
        let lines = entries.prefix(80).map { Line(time: $0.time, place: $0.place, message: $0.message) }
        let copy = Copy(savedAt: Date(), lines: Array(lines))
        if let data = try? JSONEncoder().encode(copy) {
            UserDefaults.standard.set(data, forKey: key(id))
        }
    }

    /// The saved lines and when they were saved, or nil.
    static func load(for id: UUID) -> (savedAt: Date, entries: [ExtensionErrorEntry])? {
        guard let data = UserDefaults.standard.data(forKey: key(id)),
              let copy = try? JSONDecoder().decode(Copy.self, from: data)
        else { return nil }
        let entries = copy.lines.enumerated().map { index, line in
            ExtensionErrorEntry(id: -5000 - index, time: line.time, place: line.place, message: line.message)
        }
        return (copy.savedAt, entries)
    }

    static func remove(for id: UUID) {
        UserDefaults.standard.removeObject(forKey: key(id))
        UserDefaults.standard.removeObject(forKey: liveKey(id))
    }

    // MARK: Lines sent to the app

    private static func liveKey(_ id: UUID) -> String { "extensionLiveLog.\(id.uuidString)" }

    /// Keeps a line the extension sent the app as it happened, newest last,
    /// at most 60.
    static func appendLive(place: String, message: String, time: Date, for id: UUID) {
        var lines: [Line] = []
        if let data = UserDefaults.standard.data(forKey: liveKey(id)),
           let saved = try? JSONDecoder().decode([Line].self, from: data) {
            lines = saved
        }
        lines.append(Line(time: time, place: place, message: String(message.prefix(2000))))
        if let data = try? JSONEncoder().encode(Array(lines.suffix(60))) {
            UserDefaults.standard.set(data, forKey: liveKey(id))
        }
    }

    /// The lines sent to the app, newest first.
    static func live(for id: UUID) -> [ExtensionErrorEntry] {
        guard let data = UserDefaults.standard.data(forKey: liveKey(id)),
              let lines = try? JSONDecoder().decode([Line].self, from: data)
        else { return [] }
        return lines.reversed().enumerated().map { index, line in
            ExtensionErrorEntry(id: -9000 - index, time: line.time, place: line.place, message: line.message)
        }
    }
}

/// Loads a page and says when it's there, or that it didn't come in 12 s.
@MainActor
private final class ExtensionPageLoader: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Bool, Never>?

    func load(_ url: URL, in webView: WKWebView) async -> Bool {
        webView.navigationDelegate = self
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            webView.load(URLRequest(url: url))
            Task { [weak self] in
                // A heavy extension's process can be busy for a while
                // right after launch.
                try? await Task.sleep(for: .seconds(12))
                self?.finish(false)
            }
        }
    }

    private func finish(_ loaded: Bool) {
        continuation?.resume(returning: loaded)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(false) }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) { finish(false) }
}

/// An extension's button, for the ☰ menu.
struct WebExtensionMenuItem: Identifiable {
    let id: UUID
    let title: String
    let icon: UIImage?
    let badge: String
    let isEnabled: Bool
}

/// An extension read from a file or a link, waiting for the reader's review.
/// Nothing is installed or granted until they agree.
struct WebExtensionDraft: Identifiable {
    let id = UUID()
    /// The package, copied aside: a `.zip` file or a folder.
    let package: URL
    let isFolder: Bool
    let name: String
    let version: String?
    let summary: String?
    let icon: UIImage?
    let review: ExtensionPermissionReview
    let sourceURL: URL?
    let sourceName: String
    let identity: String
    /// What WebKit noted while reading it (keys it doesn't support).
    let notes: [String]
    /// The parts it asks for that WebKit can't run.
    let compatibility: ExtensionCompatibility
}

enum WebExtensionInstallError: LocalizedError {
    case badLink
    case notFound
    case storeSentNothing

    var errorDescription: String? {
        switch self {
        case .badLink:
            return String(localized: "That link isn\u{2019}t an extension: use a Chrome Web Store or Firefox Add-ons page, or a secure (https) link to the file.")
        case .notFound:
            return String(localized: "Couldn\u{2019}t find that add-on\u{2019}s file on Firefox Add-ons.")
        case .storeSentNothing:
            return String(localized: "The Chrome Web Store didn\u{2019}t send this extension. It may have been removed, or not be offered in your country.")
        }
    }
}

/// Runs the installed extensions with WebKit's own extension support
/// (`WKWebExtensionController`): loads them, tells them about Z-Browser's
/// tabs, and answers what they ask the browser for.
///
/// Extension pages (background, popup, options) use the default website
/// data store, the same one normal tabs use, so the Browser VPN's proxy
/// (`BrowserVPN.configure`) covers their requests too.
@available(iOS 18.4, *)
@MainActor
final class WebExtensionHost: NSObject, WKWebExtensionControllerDelegate {
    static let shared = WebExtensionHost()
    /// The host once something has used it, so tab events before then cost nothing.
    private(set) static var running: WebExtensionHost?

    /// Fixed, so extension storage stays the same from launch to launch.
    private static let controllerID = UUID(uuidString: "6E1F3C52-0B7A-4D8E-9C41-2A5B7E9D0F13")!

    let controller: WKWebExtensionController
    let state = WebExtensionState()
    private let store: WebExtensionStore

    private var contexts: [UUID: WKWebExtensionContext] = [:]
    /// The `updatedAt` of the package each context was loaded from.
    private var loadedStamps: [UUID: Date] = [:]
    private var loading: Set<UUID> = []
    /// Errors reported by `loadBackgroundContent`, keyed by extension id.
    private var backgroundLoadErrors: [UUID: String] = [:]
    /// On the sites an extension's content scripts name, what a loaded
    /// page had, for its error log. Newest last, at most ten.
    private var siteVisits: [UUID: [(time: Date, message: String)]] = [:]
    /// When `loadBackgroundContent` last finished without an error.
    private var backgroundStarts: [UUID: Date] = [:]
    /// Notification tokens for `WKWebExtensionContext.errorsDidUpdateNotification`.
    private var errorObservers: [UUID: NSObjectProtocol] = [:]
    private var syncedRevision = -1
    private var tabs: [String: WebExtensionTab] = [:]
    private lazy var normalWindow = WebExtensionWindow(isPrivate: false, host: self)
    private lazy var privateWindow = WebExtensionWindow(isPrivate: true, host: self)

    /// Safari's ending for the user agent of extension pages, as normal
    /// tabs send it: without it they name no browser at all, and an
    /// extension checking which browser it's in can take a wrong turn.
    private static var extensionApplicationName: String {
        BrowserNavigationPolicy.safariApplicationName(systemVersion: UIDevice.current.systemVersion)
    }

    init(store: WebExtensionStore = .shared) {
        self.store = store
        let configuration = WKWebExtensionController.Configuration(identifier: Self.controllerID)
        // The store normal tabs use, which the Browser VPN points at its proxy.
        configuration.defaultWebsiteDataStore = .default()
        let pages = configuration.webViewConfiguration ?? WKWebViewConfiguration()
        pages.websiteDataStore = .default()
        pages.applicationNameForUserAgent = Self.extensionApplicationName
        configuration.webViewConfiguration = pages
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
    }

    /// Loads what the reader turned on and unloads what they turned off.
    /// Runs when the list changes, and the first time a page needs it.
    func sync() {
        if Self.running == nil {
            Self.running = self
            watchStore()
        }
        guard syncedRevision != store.revision else { return }
        syncedRevision = store.revision
        let wanted = Dictionary(
            store.extensions.filter(\.enabled).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let stale = contexts.filter { id, _ in
            guard let item = wanted[id] else { return true }
            return loadedStamps[id] != item.updatedAt
        }
        for (id, context) in stale {
            if let observer = errorObservers.removeValue(forKey: id) {
                NotificationCenter.default.removeObserver(observer)
            }
            backgroundLoadErrors[id] = nil
            backgroundStarts[id] = nil
            lastBeat[id] = nil
            checkedSilence.remove(id)
            try? controller.unload(context)
            contexts[id] = nil
            loadedStamps[id] = nil
            state.loaded.remove(id)
        }
        for (id, item) in wanted {
            if let context = contexts[id] {
                apply(item, to: context)
            } else if !loading.contains(id) {
                load(item)
            }
        }
        for id in state.loadErrors.keys where wanted[id] == nil {
            state.loadErrors[id] = nil
        }
    }

    /// Follows the list: a switch in Settings applies at once.
    private func watchStore() {
        withObservationTracking {
            _ = store.revision
        } onChange: {
            Task { @MainActor in
                let host = WebExtensionHost.shared
                host.sync()
                host.watchStore()
            }
        }
    }

    private func load(_ item: InstalledWebExtension) {
        guard let url = store.packageURL(of: item) else { return }
        let id = item.id
        loading.insert(id)
        Task {
            await finishLoading(id, from: url)
            loading.remove(id)
            // Changed while it loaded (turned off, updated): catch up now
            // that it's no longer loading.
            // Not after a failure, which would only fail again.
            let item = store.item(id)
            let stale = (item?.enabled ?? false) != (contexts[id] != nil)
                || (contexts[id] != nil && loadedStamps[id] != item?.updatedAt)
            if stale, state.loadErrors[id] == nil {
                syncedRevision = -1
                sync()
            }
        }
    }

    private func finishLoading(_ id: UUID, from url: URL) async {
        var url = url
        // Installed as a ZIP archive before the compatibility layer: unpacked
        // once now and kept as a folder, so it gets the layer too.
        if let item = store.item(id), !item.isFolder, let staging = try? Self.newStagingFolder() {
            let copy = staging.appendingPathComponent("package.zip")
            let archive = url
            let folder = await Task.detached(priority: .userInitiated) { () -> URL? in
                do {
                    try FileManager.default.copyItem(at: archive, to: copy)
                    return try Self.unpack(copy, isFolder: false)
                } catch {
                    return nil
                }
            }.value
            if let folder, (try? store.adoptFolder(folder, for: id)) != nil,
               let item = store.item(id), item.isFolder, let moved = store.packageURL(of: item) {
                url = moved
            }
            Self.discard(copy)
        }
        // Installed before this version of the compatibility layer: it's
        // added or brought up to date now. A
        // package kept as a ZIP file gets it when it's installed again.
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
           !ExtensionCompatLayer.isCurrent(in: url) {
            await Task.detached(priority: .userInitiated) {
                _ = try? ExtensionCompatLayer.apply(to: url)
            }.value
        }
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: url)
            guard let current = store.item(id), current.enabled, contexts[id] == nil else { return }
            let context = WKWebExtensionContext(for: webExtension)
            // Stable, so its storage and its pages' address stay its own.
            // Trailing slash keeps `baseURL` canonical for `runtime.getURL`
            // and exact `sender.url` checks.
            context.uniqueIdentifier = id.uuidString
            if let base = URL(string: "webkit-extension://\(id.uuidString.lowercased())/") {
                context.baseURL = base
            }
            apply(current, to: context)
            try controller.load(context)
            contexts[id] = context
            loadedStamps[id] = current.updatedAt
            backgroundLoadErrors[id] = nil
            backgroundStarts[id] = nil
            state.loaded.insert(id)
            state.loadErrors[id] = nil
            state.actionRevision += 1
            observeErrors(of: context, id: id)
            wakeBackground(of: context, id: id)
        } catch {
            state.loadErrors[id] = error.localizedDescription
        }
    }

    /// Watches async WebKit context errors (`backgroundContentFailedToLoad`,
    /// JS exceptions from the background) so Settings and the menu update.
    private func observeErrors(of context: WKWebExtensionContext, id: UUID) {
        if let existing = errorObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(existing)
        }
        errorObservers[id] = NotificationCenter.default.addObserver(
            forName: WKWebExtensionContext.errorsDidUpdateNotification,
            object: context,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.state.actionRevision += 1
            }
        }
    }

    /// Explicitly starts a non-persistent background worker or event page so
    /// its `runtime.onMessage` / `runtime.onConnect` listeners register before
    /// the reader opens its popup. Fire-and-forget: WebKit may leave the
    /// completion handler uncalled on a fatal worker startup crash, reporting
    /// `backgroundContentFailedToLoad` via `errorsDidUpdateNotification` instead.
    private func wakeBackground(of context: WKWebExtensionContext, id: UUID) {
        guard context.webExtension.hasBackgroundContent else { return }
        context.loadBackgroundContent { [weak self] error in
            let description = error.map(Self.describe)
            Task { @MainActor [weak self] in
                guard let self, self.contexts[id] != nil else { return }
                if let description {
                    self.backgroundLoadErrors[id] = description
                    self.backgroundStarts[id] = nil
                } else {
                    self.backgroundLoadErrors[id] = nil
                    self.backgroundStarts[id] = Date()
                }
                self.state.actionRevision += 1
            }
        }
    }

    /// The reader's switches and grants, onto a context.
    private func apply(_ item: InstalledWebExtension, to context: WKWebExtensionContext) {
        if context.hasAccessToPrivateData != item.runsInPrivateTabs {
            context.hasAccessToPrivateData = item.runsInPrivateTabs
        }
        for name in item.grantedPermissions {
            context.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: name))
        }
        // The layer's line out to the app's log. Messages to any other app
        // go nowhere (see `sendMessage`).
        if context.webExtension.requestedPermissions.contains(.nativeMessaging) {
            context.setPermissionStatus(.grantedExplicitly, for: .nativeMessaging)
        }
        for text in item.grantedMatchPatterns {
            guard let pattern = try? WKWebExtension.MatchPattern(string: text) else { continue }
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
    }

    private func id(of context: WKWebExtensionContext) -> UUID? {
        contexts.first { $0.value === context }?.key
    }

    private func name(of context: WKWebExtensionContext) -> String {
        if let id = id(of: context), let item = store.item(id) { return item.name }
        return context.webExtension.displayName ?? String(localized: "An extension")
    }

    // MARK: - Pages

    func configure(_ configuration: WKWebViewConfiguration, isPrivate: Bool) {
        // Every normal page, so an extension installed later reaches tabs
        // already open. Private pages only when one is allowed there.
        guard !isPrivate || store.hasEnabledInPrivateTabs else { return }
        sync()
        configuration.webExtensionController = controller
    }

    /// On a site an extension's content scripts name, notes in its log
    /// whether the page was hooked up to the extensions, whether the
    /// extension may reach it, and what the page itself saw.
    func pageLoaded(_ webView: WKWebView) {
        guard let url = webView.url, let host = url.host(),
              url.scheme == "https" || url.scheme == "http" else { return }
        let hooked = webView.configuration.webExtensionController === controller
        let isPrivate = !webView.configuration.websiteDataStore.isPersistent
        for (id, context) in contexts where Self.contentScripts(of: context.webExtension, name: host) {
            let access = Self.describe(context.permissionStatus(for: url))
            let content = context.hasInjectedContent(for: url)
            let summary = "page loaded on \(host): extensions hooked up \(hooked ? "yes" : "no"), "
                + "site access \(access), content for it \(content ? "yes" : "no"), private \(isPrivate ? "yes" : "no")"
            Task { [weak self, weak webView] in
                guard let webView else { return }
                let seen: String
                do {
                    let value = try await webView.evaluateJavaScript(Self.pageProbe, in: nil, contentWorld: .page)
                    seen = value as? String ?? "nothing"
                } catch {
                    seen = "couldn\u{2019}t look: \(error.localizedDescription)"
                }
                self?.noteVisit("\(summary); in the page: \(seen)", for: id)
            }
        }
    }

    private func noteVisit(_ message: String, for id: UUID) {
        var visits = siteVisits[id] ?? []
        visits.append((Date(), message))
        siteVisits[id] = Array(visits.suffix(10))
    }

    /// Whether a content script of [webExtension] names [host] itself,
    /// not through a wildcard.
    private static func contentScripts(of webExtension: WKWebExtension, name host: String) -> Bool {
        let entries = webExtension.manifest["content_scripts"] as? [[String: Any]] ?? []
        return entries.contains { entry in
            (entry["matches"] as? [String] ?? []).contains { pattern in
                guard let range = pattern.range(of: "://") else { return false }
                let rest = pattern[range.upperBound...]
                return rest.prefix { $0 != "/" } == host
            }
        }
    }

    private static func describe(_ status: WKWebExtensionContext.PermissionStatus) -> String {
        switch status {
        case .deniedExplicitly: "denied"
        case .deniedImplicitly: "denied implicitly"
        case .requestedImplicitly: "requested implicitly"
        case .unknown: "unknown"
        case .requestedExplicitly: "requested"
        case .grantedImplicitly: "granted implicitly"
        case .grantedExplicitly: "granted"
        @unknown default: "status \(status.rawValue)"
        }
    }

    /// What the page's own world sees: the page-world script's mark (which
    /// the content scripts take away once they run) and the extension API.
    private static let pageProbe = """
        (function () {
          var root = document.documentElement;
          var page = root && root.getAttribute("data-zbrowser-page");
          var content = root && root.getAttribute("data-zbrowser-content");
          var api = window.browser || window.chrome;
          var runtime = api && api.runtime;
          return "page-world script " + (page ? "ran (" + page + ")" : "didn’t run")
            + ", content scripts " + (content ? "ran" : "didn’t run")
            + ", browser " + (api ? "yes" : "no")
            + ", runtime " + (runtime ? "yes" : "no")
            + ", sendMessage " + (runtime && runtime.sendMessage ? "visible" : "hidden");
        })()
        """

    func tab(for page: OpenPage) -> WebExtensionTab {
        if let tab = tabs[page.id] { return tab }
        let tab = WebExtensionTab(pageID: page.id, host: self)
        tabs[page.id] = tab
        return tab
    }

    func window(isPrivate: Bool) -> WebExtensionWindow {
        isPrivate ? privateWindow : normalWindow
    }

    func tabs(isPrivate: Bool) -> [WebExtensionTab] {
        OpenPagesStore.shared.allPages.filter { $0.model.isPrivate == isPrivate }.map(tab(for:))
    }

    func activeTab(isPrivate: Bool) -> WebExtensionTab? {
        guard let page = OpenPagesStore.shared.active, page.model.isPrivate == isPrivate else { return nil }
        return tab(for: page)
    }

    func pageOpened(_ page: OpenPage) {
        // Every tab, an extension's own too: WebKit finds the tab of a
        // content script's message only among the tabs it was told opened.
        // Before the page loads, so its first messages have a tab already.
        guard !contexts.isEmpty else { return }
        controller.didOpenTab(tab(for: page))
    }

    func pageClosed(_ page: OpenPage) {
        guard let tab = tabs.removeValue(forKey: page.id), !contexts.isEmpty else { return }
        controller.didCloseTab(tab, windowIsClosing: false)
    }

    func pageActivated(_ page: OpenPage, previous: OpenPage?) {
        guard !contexts.isEmpty else { return }
        if previous?.model.isPrivate != page.model.isPrivate {
            controller.didFocusWindow(window(isPrivate: page.model.isPrivate))
        }
        controller.didActivateTab(tab(for: page), previousActiveTab: previous.map(tab(for:)))
    }

    func pageChanged(_ page: OpenPage) {
        guard !contexts.isEmpty else { return }
        controller.didChangeTabProperties([.URL, .title, .loading], for: tab(for: page))
    }

    // MARK: - Buttons

    /// The buttons of the extensions loaded for [model]'s page.
    func menuItems(for model: MiniBrowserModel) -> [WebExtensionMenuItem] {
        _ = state.actionRevision
        _ = state.loaded
        let page = OpenPagesStore.shared.allPages.first { $0.model === model }
        let tab = page.map(tab(for:))
        return store.extensions.compactMap { item in
            guard let context = contexts[item.id], !model.isPrivate || context.hasAccessToPrivateData,
                  let action = context.action(for: tab)
            else { return nil }
            let label = action.label.isEmpty ? item.name : action.label
            return WebExtensionMenuItem(
                id: item.id,
                title: label,
                // Drawn at 28 pt in the menu's extension row.
                icon: action.icon(for: CGSize(width: 32, height: 32)),
                badge: action.badgeText,
                isEnabled: action.isEnabled
            )
        }
    }

    /// Taps an extension's button on [model]'s page: its popup opens, or it
    /// does its work. Counts as the reader using it on that page (`activeTab`).
    func performAction(_ id: UUID, on model: MiniBrowserModel) {
        guard let context = contexts[id] else { return }
        // Wake the background at action time too: iOS suspends idle
        // non-persistent backgrounds, and WebKit's `runtime.connect` only
        // reaches contexts alive when the port opens.
        wakeBackground(of: context, id: id)
        let page = OpenPagesStore.shared.allPages.first { $0.model === model }
        let tab = page.map(tab(for:))
        // Its log says what a tap did, for an extension whose button seems
        // to do nothing.
        let manifest = context.webExtension.manifest
        let declared = ["action", "browser_action", "page_action"].lazy
            .compactMap { (manifest[$0] as? [String: Any])?["default_popup"] as? String }.first
        if let action = context.action(for: tab) {
            noteVisit("button tapped: enabled \(action.isEnabled ? "yes" : "no"), popup \(action.presentsPopup ? "yes" : "no")"
                + ", manifest popup \(declared.map { "\"\($0.prefix(60))\"" } ?? "none")", for: id)
        } else {
            noteVisit("button tapped: WebKit has no button for this tab", for: id)
        }
        popupAsked[id] = nil
        buttonTapped[id] = Date()
        // WebKit opens a popup only while it thinks none is open. A popup
        // it still counts as open, though none of ours is on screen, would
        // swallow the tap, so it's closed first.
        if openPopups[id] == nil, let action = context.action(for: tab), action.presentsPopup {
            action.closePopup()
        }
        context.performAction(for: tab)
        let tapped = Date()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, self.popupAsked[id] == nil else { return }
            // Whether WebKit began loading the popup page at all, and which
            // of the extension's own pages it is.
            let page: String
            if let webView = context.action(for: tab)?.popupWebView {
                let path = webView.url.map { $0.path + ($0.fragment.map { "#" + $0 } ?? "") } ?? "no address yet"
                page = "popup page \(webView.isLoading ? "still loading" : "loaded") (\(path.prefix(80)))"
            } else {
                page = "no popup page made"
            }
            self.noteVisit("button tapped: WebKit didn\u{2019}t ask for a popup within 3 s; \(page)", for: id)
            if let webView = context.action(for: tab)?.popupWebView {
                await self.tracePopupPage(webView, of: id, tappedAt: tapped)
            }
        }
    }

    /// Follows a popup page that's slow to load, for up to 30 s: whether it
    /// answers at all (a busy or stuck page doesn't), how far it got, and
    /// when it finishes or WebKit asks to show it.
    private func tracePopupPage(_ webView: WKWebView, of id: UUID, tappedAt tapped: Date) async {
        let probe = "[document.readyState, document.scripts.length, performance.getEntriesByType('resource').filter(function (e) { return e.responseEnd === 0; }).length, performance.getEntriesByType('resource').length].join(' ')"
        let reply = PopupProbeReply()
        webView.evaluateJavaScript(probe) { result, _ in
            reply.text = result as? String ?? "no answer"
        }
        for _ in 0..<30 where reply.text == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let answer = reply.text
        let progress = Int(webView.estimatedProgress * 100)
        if let answer {
            let parts = answer.split(separator: " ")
            noteVisit(parts.count == 4
                ? "popup page answers: state \(parts[0]), \(parts[1]) scripts, \(parts[3]) files (\(parts[2]) unfinished), progress \(progress)%"
                : "popup page answers: \(answer.prefix(80)), progress \(progress)%", for: id)
        } else {
            noteVisit("popup page doesn\u{2019}t answer within 3 s (its page is busy or stuck), progress \(progress)%", for: id)
        }
        while Date().timeIntervalSince(tapped) < 30 {
            try? await Task.sleep(for: .seconds(1))
            let seconds = Int(Date().timeIntervalSince(tapped))
            if popupAsked[id] != nil {
                noteVisit("WebKit asked for the popup after \(seconds) s", for: id)
                return
            }
            if !webView.isLoading {
                noteVisit("popup page finished loading after \(seconds) s", for: id)
                return
            }
        }
        noteVisit("popup page still loading after 30 s, progress \(Int(webView.estimatedProgress * 100))%", for: id)
    }

    /// What a slow popup page said when asked how far it got.
    private final class PopupProbeReply {
        var text: String?
    }

    /// When WebKit last asked to show an extension's popup.
    private var popupAsked: [UUID: Date] = [:]
    /// Extensions whose popup is on screen now.
    private var openPopups: [UUID: Date] = [:]
    /// When each extension's popup last closed, and its button was last tapped.
    private var popupClosed: [UUID: Date] = [:]
    private var buttonTapped: [UUID: Date] = [:]

    /// The extension's options page, in a web view of its own.
    func optionsWebView(for id: UUID) -> WKWebView? {
        guard let context = contexts[id], let url = context.optionsPageURL,
              let configuration = context.webViewConfiguration
        else { return nil }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.load(URLRequest(url: url))
        return webView
    }

    func hasOptionsPage(_ id: UUID) -> Bool {
        contexts[id]?.optionsPageURL != nil
    }

    // MARK: - Error log

    /// Where a loaded extension stands, for its Errors section: whether its
    /// package has the compatibility layer, and whether its background
    /// started.
    func statusLines(for id: UUID) -> [String] {
        guard let context = contexts[id], let item = store.item(id),
              let package = store.packageURL(of: item)
        else { return [] }
        var lines: [String] = []
        if ExtensionCompatLayer.isCurrent(in: package) {
            lines.append(String(localized: "Compatibility layer: added"))
        } else {
            lines.append(String(localized: "Compatibility layer: missing"))
        }
        if context.webExtension.hasBackgroundContent {
            if let started = backgroundStarts[id] {
                let time = started.formatted(date: .omitted, time: .standard)
                lines.append(String(localized: "Background: started at \(time)"))
            } else if backgroundLoadErrors[id] != nil {
                lines.append(String(localized: "Background: didn\u{2019}t start"))
            } else {
                lines.append(String(localized: "Background: not started yet"))
            }
        }
        return lines
    }

    /// What went wrong in a loaded extension, newest first: what its own
    /// code ran into (kept by the compatibility layer) and what WebKit noted
    /// (manifest errors, context errors, and background load failures).
    func errorLog(for id: UUID) async -> ExtensionErrorLog {
        guard let context = contexts[id] else { return .unavailable }
        var fromWebKit: [ExtensionErrorEntry] = []
        var seen = Set<String>()
        for (index, visit) in (siteVisits[id] ?? []).reversed().enumerated() {
            fromWebKit.append(ExtensionErrorEntry(id: -1000 - index, time: visit.time, place: "Iris", message: visit.message))
            seen.insert("Iris|\(visit.message)")
        }
        func addWebKit(_ place: String, _ message: String) {
            guard !message.isEmpty, seen.insert("\(place)|\(message)").inserted else { return }
            fromWebKit.append(ExtensionErrorEntry(id: -1 - fromWebKit.count, time: nil, place: place, message: message))
        }
        if let bgError = backgroundLoadErrors[id] {
            addWebKit("WebKit (background)", bgError)
        }
        for error in context.errors {
            addWebKit("WebKit", Self.describe(error))
        }
        for error in context.webExtension.errors {
            addWebKit("WebKit (manifest)", Self.describe(error))
        }
        // What the extension sent the app as it ran: there even when its
        // pages don't answer.
        let live = SavedExtensionLog.live(for: id)
        let value: Any?
        switch await runInErrorsPage(of: id, ExtensionCompatLayer.readScript) {
        case .missing:
            let all = live + fromWebKit
            return all.isEmpty ? .notRecorded : .entries(all)
        case .failed:
            // Its own log is kept in its pages; when they don't answer, the
            // extension's process is busy or stuck. The copy saved the last
            // time it answered fills in, after what's new since.
            var shown = live + fromWebKit
            for line in live { seen.insert("\(line.place)|\(line.message)") }
            if let saved = SavedExtensionLog.load(for: id) {
                let time = saved.savedAt.formatted(date: .abbreviated, time: .standard)
                shown.insert(ExtensionErrorEntry(id: -998, time: saved.savedAt, place: "Iris",
                    message: "the lines below this one were saved at \(time)"), at: shown.count)
                shown += saved.entries.filter { seen.insert("\($0.place)|\($0.message)").inserted }
            }
            shown.insert(ExtensionErrorEntry(id: -999, time: Date(), place: "Iris",
                message: "couldn\u{2019}t read the extension\u{2019}s own log: its pages don\u{2019}t answer (busy or stuck)"), at: 0)
            return .entries(shown)
        case .ran(let result): value = result
        }
        let rows = value as? [[Any]] ?? []
        let logged = rows.enumerated().compactMap { index, row -> ExtensionErrorEntry? in
            guard row.count == 3, var message = row[2] as? String else { return nil }
            if message == "__seen__" {
                message = String(localized: "Compatibility layer ran here")
            } else if message == "__seen_unwatched__" {
                message = String(localized: "Compatibility layer ran here, but couldn\u{2019}t watch its messages")
            }
            let time = (row[0] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            return ExtensionErrorEntry(id: index, time: time, place: row[1] as? String ?? "", message: message)
        }
        // Lines the extension's own log already has aren't repeated.
        let known = Set(logged.map { "\($0.place)|\($0.message)" })
        let sentOnly = live.filter { !known.contains("\($0.place)|\($0.message)") }
        let all = logged + sentOnly + fromWebKit
        // Kept for the next launch, and for when its pages don't answer.
        SavedExtensionLog.save(all, for: id)
        return .entries(all)
    }

    private nonisolated static func describe(_ error: any Error) -> String {
        let ns = error as NSError
        var parts = [ns.localizedDescription]
        if let debug = ns.userInfo[NSDebugDescriptionErrorKey] as? String,
           !debug.isEmpty, debug != ns.localizedDescription {
            parts.append(debug)
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            let text = underlying.localizedDescription
            if !text.isEmpty, !parts.contains(text) { parts.append(text) }
        }
        return "\(parts.joined(separator: " — ")) [\(ns.domain) \(ns.code)]"
    }

    func clearErrorLog(for id: UUID) async {
        backgroundLoadErrors[id] = nil
        siteVisits[id] = nil
        SavedExtensionLog.remove(for: id)
        _ = await runInErrorsPage(of: id, ExtensionCompatLayer.clearScript)
    }

    private enum ErrorsPageRun {
        /// The package has no errors page: installed before the layer.
        case missing
        /// It didn't load, or the script failed.
        case failed
        case ran(Any?)
    }

    /// Runs [source] in the extension's own errors page, which shares its
    /// storage, in a web view that goes away afterwards.
    private func runInErrorsPage(of id: UUID, _ source: String) async -> ErrorsPageRun {
        guard let context = contexts[id], let configuration = context.webViewConfiguration,
              let item = store.item(id), let package = store.packageURL(of: item)
        else { return .failed }
        guard FileManager.default.fileExists(atPath: package.appendingPathComponent(ExtensionCompatLayer.errorsPage).path)
        else { return .missing }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let loader = ExtensionPageLoader()
        guard await loader.load(context.baseURL.appendingPathComponent(ExtensionCompatLayer.errorsPage), in: webView) else {
            return .failed
        }
        do {
            return .ran(try await webView.callAsyncJavaScript(source, contentWorld: .page))
        } catch {
            return .failed
        }
    }

    // MARK: - Installing

    /// Reads a package picked in Files: a `.zip`, `.xpi` or `.crx` file, or
    /// a folder holding a manifest.json.
    func draft(fromFile url: URL) async throws -> WebExtensionDraft {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true {
            guard let root = Self.manifestFolder(in: url) else { throw ExtensionPackage.Failure.notAnExtension }
            let staging = try Self.newStagingFolder()
            let folder = staging.appendingPathComponent("package", isDirectory: true)
            do {
                try FileManager.default.copyItem(at: root, to: folder)
                guard !Self.hasLinks(in: folder) else { throw ExtensionArchive.Failure.unsafeName }
            } catch {
                Self.discard(folder)
                throw error
            }
            return try await draft(package: folder, isFolder: true, sourceURL: nil, sourceName: url.lastPathComponent, storeID: nil)
        }
        // An App Store app: only its Safari extension is taken out.
        if url.pathExtension.lowercased() == "ipa" {
            let staging = try Self.newStagingFolder()
            let folder = staging.appendingPathComponent("package", isDirectory: true)
            let appName: String
            do {
                appName = try await Task.detached(priority: .userInitiated) {
                    try AppStoreExtension.extract(fromIPA: url, to: folder)
                }.value
                guard !Self.hasLinks(in: folder) else { throw ExtensionArchive.Failure.unsafeName }
            } catch {
                Self.discard(folder)
                throw error
            }
            return try await draft(
                package: folder, isFolder: true, sourceURL: nil,
                sourceName: String(localized: "\(appName) (App Store app)"), storeID: nil
            )
        }
        if let size = values?.fileSize, size > ExtensionPackage.maxBytes { throw ExtensionPackage.Failure.tooLarge }
        let archive = try ExtensionPackage.archive(from: Data(contentsOf: url))
        let file = try Self.stage(archive)
        return try await draft(package: file, isFolder: false, sourceURL: nil, sourceName: url.lastPathComponent, storeID: nil)
    }

    /// Downloads a package from a store page or a direct link, through the
    /// Browser VPN while it's on.
    func draft(fromLink text: String) async throws -> WebExtensionDraft {
        guard let link = ExtensionLink.parse(text) else { throw WebExtensionInstallError.badLink }
        var downloadURL = link.downloadURL
        if let lookup = link.firefoxLookupURL {
            let answer = try await Self.download(lookup, maxBytes: 2 * 1024 * 1024)
            guard let file = ExtensionLink.firefoxFileURL(inLookup: answer) else { throw WebExtensionInstallError.notFound }
            downloadURL = file
        }
        guard let downloadURL else { throw WebExtensionInstallError.badLink }
        let data = try await Self.download(downloadURL, maxBytes: ExtensionPackage.maxBytes)
        if case .chromeWebStore = link, data.isEmpty { throw WebExtensionInstallError.storeSentNothing }
        let file = try Self.stage(ExtensionPackage.archive(from: data))
        var storeID: String?
        if case .chromeWebStore(let id) = link { storeID = id }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pageURL = URL(string: trimmed).flatMap { $0.scheme == nil ? URL(string: "https://" + trimmed) : $0 }
        return try await draft(
            package: file, isFolder: false, sourceURL: pageURL ?? downloadURL,
            sourceName: link.sourceDescription, storeID: storeID
        )
    }

    private func draft(
        package original: URL, isFolder wasFolder: Bool, sourceURL: URL?, sourceName: String, storeID: String?
    ) async throws -> WebExtensionDraft {
        // Unpacked, so the compatibility layer can go in before WebKit
        // reads it. Away from the main thread: a large one takes a moment.
        let package: URL
        do {
            package = try await Task.detached(priority: .userInitiated) {
                try Self.unpack(original, isFolder: wasFolder)
            }.value
        } catch {
            Self.discard(original)
            throw error
        }
        let isFolder = true
        let webExtension: WKWebExtension
        do {
            webExtension = try await WKWebExtension(resourceBaseURL: package)
        } catch {
            Self.discard(package)
            throw error
        }
        let review = ExtensionPermissionReview(
            permissions: ExtensionCompatLayer.authorPermissions(webExtension.requestedPermissions.map(\.rawValue), in: package),
            matchPatterns: webExtension.allRequestedMatchPatterns.map(\.string),
            optionalPermissions: webExtension.optionalPermissions.map(\.rawValue),
            optionalMatchPatterns: webExtension.optionalPermissionMatchPatterns.map(\.string)
        )
        let name = webExtension.displayName ?? webExtension.displayShortName ?? sourceName
        return WebExtensionDraft(
            package: package,
            isFolder: isFolder,
            name: name,
            version: webExtension.displayVersion ?? webExtension.version,
            summary: webExtension.displayDescription,
            icon: webExtension.icon(for: CGSize(width: 64, height: 64)),
            review: review,
            sourceURL: sourceURL,
            sourceName: sourceName,
            identity: WebExtensionIdentity.of(webExtension.manifest, storeID: storeID, name: name),
            notes: webExtension.errors.map(\.localizedDescription),
            compatibility: ExtensionCompatibility(
                manifest: webExtension.manifest,
                supported: Set(
                    webExtension.requestedPermissions.map(\.rawValue)
                        + webExtension.optionalPermissions.map(\.rawValue)
                )
            )
        )
    }

    /// Installs a reviewed draft and grants what it asked for up front. An
    /// installed extension with the same identity is replaced and keeps its
    /// switches and its data.
    @discardableResult
    func install(_ draft: WebExtensionDraft) throws -> InstalledWebExtension {
        let old = store.item(identity: draft.identity)
        let id = old?.id ?? UUID()
        let now = Date()
        let item = InstalledWebExtension(
            id: id,
            name: draft.name,
            version: draft.version,
            enabled: old?.enabled ?? true,
            runsInPrivateTabs: old?.runsInPrivateTabs ?? false,
            installedAt: old?.installedAt ?? now,
            updatedAt: now,
            sourceURL: draft.sourceURL,
            sourceName: draft.sourceName,
            packageName: id.uuidString + (draft.isFolder ? "" : ".zip"),
            identity: draft.identity,
            grantedPermissions: draft.review.grantedPermissions,
            grantedMatchPatterns: draft.review.grantedMatchPatterns
        )
        defer { Self.discard(draft.package) }
        try store.add(item, package: draft.package)
        sync()
        return item
    }

    /// The installed extension a draft would replace.
    func replaced(by draft: WebExtensionDraft) -> InstalledWebExtension? {
        store.item(identity: draft.identity)
    }

    /// Throws a draft away without installing it.
    func cancel(_ draft: WebExtensionDraft) {
        Self.discard(draft.package)
    }

    /// The package as a folder with the compatibility layer in it: an
    /// archive is unpacked next to itself, then removed.
    nonisolated private static func unpack(_ package: URL, isFolder: Bool) throws -> URL {
        var folder = package
        if !isFolder {
            let unpacked = package.deletingLastPathComponent().appendingPathComponent("package", isDirectory: true)
            try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
            try ExtensionArchive.extract(Data(contentsOf: package), to: unpacked)
            guard let root = manifestFolder(in: unpacked) else { throw ExtensionPackage.Failure.notAnExtension }
            try? FileManager.default.removeItem(at: package)
            folder = root
        }
        try ExtensionCompatLayer.apply(to: folder)
        return folder
    }

    /// Whether anything under [folder] is a link, which could point WebKit
    /// at files outside the package.
    nonisolated private static func hasLinks(in folder: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []
        ) else { return true }
        for case let file as URL in walker
        where (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            return true
        }
        return false
    }

    /// The folder holding manifest.json: [folder] itself, or its only subfolder.
    nonisolated private static func manifestFolder(in folder: URL) -> URL? {
        let manager = FileManager.default
        if manager.fileExists(atPath: folder.appendingPathComponent("manifest.json").path) { return folder }
        let children = (try? manager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        let folders = children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        guard folders.count == 1,
              manager.fileExists(atPath: folders[0].appendingPathComponent("manifest.json").path)
        else { return nil }
        return folders[0]
    }

    /// Writes an archive to a staging folder of its own.
    private static func stage(_ archive: Data) throws -> URL {
        let file = try newStagingFolder().appendingPathComponent("package.zip")
        do {
            try archive.write(to: file)
        } catch {
            discard(file)
            throw error
        }
        return file
    }

    private static func newStagingFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("extension-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Removes a staged package and the folder it was staged in.
    private static func discard(_ package: URL) {
        // The staging folder: the package's parent, or further up when the
        // manifest sat in a subfolder of the unpacked archive.
        var folder = package.deletingLastPathComponent()
        for _ in 0..<3 where !folder.lastPathComponent.hasPrefix("extension-") {
            folder = folder.deletingLastPathComponent()
        }
        if folder.lastPathComponent.hasPrefix("extension-"),
           folder.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
            try? FileManager.default.removeItem(at: folder)
        } else {
            try? FileManager.default.removeItem(at: package)
        }
    }

    /// `https` only, through the Browser VPN while it's on, at most [maxBytes].
    private static func download(_ url: URL, maxBytes: Int) async throws -> Data {
        guard url.scheme?.lowercased() == "https", url.host != nil else { throw UserScriptError.notSecure(url) }
        guard let configuration = BrowserVPN.shared.userScriptConfiguration(for: [url]) else {
            throw UserScriptError.offline
        }
        configuration.timeoutIntervalForRequest = 60
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let transfer = UserScriptTransfer(maxBytes: maxBytes) { next in
            next.scheme?.lowercased() == "https"
        }
        let (data, response) = try await transfer.run(request, configuration: configuration)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw UserScriptError.download(url)
        }
        return data
    }

    // MARK: - WKWebExtensionControllerDelegate

    /// `runtime.sendNativeMessage`. The layer's log lines are kept; there is
    /// no other app to talk to, so anything else is refused.
    func webExtensionController(
        _ controller: WKWebExtensionController,
        sendMessage message: Any,
        toApplicationWithIdentifier applicationIdentifier: String?,
        for extensionContext: WKWebExtensionContext,
        replyHandler: @escaping (Any?, (any Error)?) -> Void
    ) {
        let refuse = {
            replyHandler(nil, NSError(domain: "ZBrowserNativeMessaging", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "No app answers this message."]))
        }
        let id = contexts.first(where: { $0.value === extensionContext })?.key
        guard applicationIdentifier == ExtensionCompatLayer.logApplication else {
            // An app of its own, like a password manager's desktop app: none
            // answers here. Some extensions wait for the "no" before going
            // on (Bitwarden, to show its vault), so the first ones come at
            // once; but they also ask again at once, thousands of times a
            // second, so asking again and again gets its "no" later and later.
            let delay = id.map { noteNativeCall(to: applicationIdentifier, kind: "message", from: $0) } ?? 0
            guard delay > 0 else { return refuse() }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                refuse()
            }
            return
        }
        guard let body = message as? [String: Any], let id else { return refuse() }
        if body["zbrowserBeat"] != nil {
            noteBeat(of: id)
            noteLoad(
                of: id,
                busy: (body["busy"] as? NSNumber)?.doubleValue ?? 0,
                lines: (body["lines"] as? NSNumber)?.intValue ?? 0
            )
            replyHandler(nil, nil)
            return
        }
        guard let text = body["zbrowserLog"] as? String else { return refuse() }
        let time = (body["time"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? Date()
        SavedExtensionLog.appendLive(place: body["where"] as? String ?? "", message: text, time: time, for: id)
        replyHandler(nil, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext
    ) -> [any WKWebExtensionWindow] {
        var windows: [any WKWebExtensionWindow] = [normalWindow]
        if extensionContext.hasAccessToPrivateData,
           OpenPagesStore.shared.allPages.contains(where: \.model.isPrivate) {
            windows.append(privateWindow)
        }
        return windows
    }

    func webExtensionController(
        _ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext
    ) -> (any WKWebExtensionWindow)? {
        guard OpenPagesStore.shared.showsPrivate else { return normalWindow }
        return extensionContext.hasAccessToPrivateData ? privateWindow : nil
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void
    ) {
        let pages = OpenPagesStore.shared
        // A new tab opens in the section on screen: not in the private one
        // for an extension that isn't allowed there.
        if pages.showsPrivate, !extensionContext.hasAccessToPrivateData {
            completionHandler(nil, CocoaError(.userCancelled))
            return
        }
        let page = pages.open(url: configuration.url)
        completionHandler(tab(for: page), nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openOptionsPageFor extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard let id = id(of: extensionContext), let webView = optionsWebView(for: id) else {
            completionHandler(nil)
            return
        }
        present(webView, title: name(of: extensionContext))
        completionHandler(nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void
    ) {
        let names = permissions.map(\.rawValue).sorted()
        ask(extensionContext, for: names.map(ExtensionPermissionReview.title(for:))) { [weak self] allowed in
            if allowed, let id = self?.id(of: extensionContext) {
                self?.store.grant(permissions: names, matchPatterns: [], to: id)
            }
            completionHandler(allowed ? permissions : [], nil)
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void
    ) {
        let patterns = matchPatterns.map(\.string).sorted()
        let sites = patterns.contains(where: ExtensionPermissionReview.matchesAllSites)
            ? [String(localized: "Every website")]
            : ExtensionPermissionReview.siteNames(patterns)
        ask(extensionContext, for: sites) { [weak self] allowed in
            if allowed, let id = self?.id(of: extensionContext) {
                self?.store.grant(permissions: [], matchPatterns: patterns, to: id)
            }
            completionHandler(allowed ? matchPatterns : [], nil)
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<URL>, Date?) -> Void
    ) {
        let hosts = Array(Set(urls.compactMap(\.host))).sorted()
        ask(extensionContext, for: hosts) { allowed in
            // For this time only: a lasting grant comes through match patterns.
            completionHandler(allowed ? urls : [], nil)
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        presentActionPopup action: WKWebExtension.Action,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        let extensionID = id(of: context)
        if let extensionID { popupAsked[extensionID] = Date() }
        // A popup that closes itself (after filling a password, say) and asks
        // to open again straight away, with no tap on its button, would only
        // flash: it's left closed.
        if let extensionID, let closed = popupClosed[extensionID], Date().timeIntervalSince(closed) < 2,
           (buttonTapped[extensionID] ?? .distantPast) < closed {
            noteVisit("popup asked to open again right after it closed, with no tap: left closed", for: extensionID)
            action.closePopup()
            completionHandler(nil)
            return
        }
        guard let content = action.popupViewController, let top = Self.topViewController() else {
            if let extensionID {
                noteVisit("popup couldn\u{2019}t open: " + (action.popupViewController == nil
                    ? "WebKit gave no popup view" : "nothing on screen to show it on"), for: extensionID)
            }
            completionHandler(CocoaError(.featureUnsupported))
            return
        }
        let size = id(of: context).flatMap { store.item($0)?.popupFit } ?? .fit
        let popup = WebExtensionPopupController(content: content, webView: action.popupWebView, size: size) { [weak self, weak action] in
            // WebKit must hear the popup closed, or it ignores the next
            // taps on the button.
            action?.closePopup()
            if let extensionID {
                self?.openPopups[extensionID] = nil
                self?.popupClosed[extensionID] = Date()
            }
        }
        if let extensionID { openPopups[extensionID] = Date() }
        popup.modalPresentationStyle = .pageSheet
        if let sheet = popup.sheetPresentationController {
            // Full height first: popups are made for a fixed desktop size
            // and a half sheet cuts off their lower part. It can still be
            // pulled down to half.
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = .large
            sheet.prefersGrabberVisible = true
        }
        if let webView = action.popupWebView {
            webView.scrollView.isScrollEnabled = true
            webView.scrollView.alwaysBounceVertical = true
        }
        top.present(popup, animated: true)
        completionHandler(nil)
    }

    /// `runtime.connectNative`: no app is there to talk to, but the
    /// connection is left open and quiet rather than failed, which some
    /// extensions answer by connecting again straight away.
    func webExtensionController(
        _ controller: WKWebExtensionController,
        connectUsing port: WKWebExtension.MessagePort,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        if let id = id(of: extensionContext) {
            _ = noteNativeCall(to: port.applicationIdentifier, kind: "connection", from: id)
        }
        port.messageHandler = { _, _ in }
        quietPorts.append(port)
        if quietPorts.count > 8 { quietPorts.removeFirst().disconnect() }
        completionHandler(nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        didUpdate action: WKWebExtension.Action,
        forExtensionContext context: WKWebExtensionContext
    ) {
        state.actionRevision += 1
    }

    // MARK: - Apps that aren't here

    private var quietPorts: [WKWebExtension.MessagePort] = []
    /// Calls to other apps since the last note in the log: which app, how
    /// often. The log says so on the first call, then once a minute.
    private var nativeCalls: [UUID: (since: Date, count: Int, apps: Set<String>)] = [:]
    /// When each extension's recent calls came, for how long the next "no" waits.
    private var recentNativeCalls: [UUID: [Date]] = [:]

    /// How long the "no" to a call waits: none for the first few in 10 s,
    /// then longer with each, up to 3 s.
    nonisolated static func nativeRefusalDelay(afterRecentCalls count: Int) -> TimeInterval {
        count <= 3 ? 0 : min(3, 0.25 * Double(count - 3))
    }

    /// Notes a call to another app and says how long its "no" should wait.
    private func noteNativeCall(to app: String?, kind: String, from id: UUID) -> TimeInterval {
        let now = Date()
        let recent = (recentNativeCalls[id] ?? []).filter { now.timeIntervalSince($0) < 10 } + [now]
        recentNativeCalls[id] = Array(recent.suffix(50))
        let delay = Self.nativeRefusalDelay(afterRecentCalls: recent.count)

        let name = app ?? "no app named"
        let quoted = { (apps: Set<String>) in apps.sorted().map { "\"\($0.prefix(60))\"" }.joined(separator: ", ") }
        guard var entry = nativeCalls[id] else {
            noteVisit("asked for an app that isn\u{2019}t here (\(quoted([name]))) by \(kind); "
                + "it\u{2019}s told no, later and later if it keeps asking", for: id)
            nativeCalls[id] = (now, 0, [])
            return delay
        }
        entry.count += 1
        entry.apps.insert(name)
        if now.timeIntervalSince(entry.since) >= 60 {
            noteVisit("asked for an app that isn\u{2019}t here (\(quoted(entry.apps))) "
                + "\(entry.count) time\(entry.count == 1 ? "" : "s") in \(Int(now.timeIntervalSince(entry.since))) s", for: id)
            entry = (now, 0, [])
        }
        nativeCalls[id] = entry
        return delay
    }

    // MARK: - Stuck backgrounds

    /// When each background's last beat came: the layer sends one every 10 s.
    private var lastBeat: [UUID: Date] = [:]
    /// Silences already checked and found harmless (the background was let
    /// go while idle): not checked again until it beats again.
    private var checkedSilence: Set<UUID> = []
    private var checking: Set<UUID> = []
    private var guardTask: Task<Void, Never>?

    /// No beat for this long, and its pages don't load: stuck.
    private static let silenceLimit: TimeInterval = 40

    private func noteBeat(of id: UUID) {
        lastBeat[id] = Date()
        checkedSilence.remove(id)
        guard guardTask == nil else { return }
        guardTask = Task { @MainActor [weak self] in
            var lastTick = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self else { return }
                let now = Date()
                // Asleep in the background: nothing beat meanwhile, which
                // says nothing about being stuck. Count from now.
                if now.timeIntervalSince(lastTick) > 25 || UIApplication.shared.applicationState != .active {
                    for id in self.lastBeat.keys { self.lastBeat[id] = now }
                    self.loads.removeAll()
                    lastTick = now
                    continue
                }
                lastTick = now
                for (id, beat) in self.lastBeat
                where now.timeIntervalSince(beat) > Self.silenceLimit
                    && !self.checking.contains(id) && !self.checkedSilence.contains(id) {
                    await self.checkSilence(of: id, since: beat)
                }
            }
        }
    }

    /// A background gone quiet is either let go by WebKit while idle, or
    /// stuck in its own code, which keeps the phone busy and warm. Stuck,
    /// its process can't load a page either: the errors page tells which.
    private func checkSilence(of id: UUID, since beat: Date) async {
        guard contexts[id] != nil else { return }
        checking.insert(id)
        let run = await runInErrorsPage(of: id, "return 1")
        checking.remove(id)
        guard lastBeat[id] == beat else { return }
        if case .failed = run {
            turnOffStuck(id)
        } else {
            checkedSilence.insert(id)
        }
    }

    private func turnOffStuck(_ id: UUID) {
        guard let item = store.item(id), item.enabled else { return }
        lastBeat[id] = nil
        SavedExtensionLog.appendLive(
            place: "Iris",
            message: "Turned off: its background stopped answering for over \(Int(Self.silenceLimit)) seconds, which keeps the phone busy and warm.",
            time: Date(),
            for: id
        )
        store.setEnabled(false, for: id)
        OpenPagesStore.shared.active?.model.showNotice(
            String(localized: "\(item.name) froze and was turned off. Turn it back on in Settings \u{203A} Extensions."),
            symbol: "puzzlepiece.extension"
        )
    }

    // MARK: - Busy backgrounds

    /// What each background's last beats said, newest last, at most six:
    /// about a minute.
    private var loads: [UUID: [(busy: Double, lines: Int)]] = [:]
    /// Asked once each launch: "Keep on" is an answer that holds.
    private var askedAboutLoad: Set<UUID> = []

    /// Busy at least half of the last 50 s, or logging over 500 lines in
    /// them: working hard enough to drain the battery and warm the phone.
    nonisolated static func isBusy(_ beats: [(busy: Double, lines: Int)]) -> Bool {
        let recent = beats.suffix(5)
        guard recent.count == 5 else { return false }
        return recent.reduce(0) { $0 + $1.busy } >= 25_000 || recent.reduce(0) { $0 + $1.lines } >= 500
    }

    private func noteLoad(of id: UUID, busy: Double, lines: Int) {
        // Beats from while the app was away don't count: the warning is for
        // what happens while you use it.
        guard UIApplication.shared.applicationState == .active else {
            loads[id] = nil
            return
        }
        var beats = loads[id] ?? []
        beats.append((busy, lines))
        loads[id] = Array(beats.suffix(6))
        guard Self.isBusy(beats), !askedAboutLoad.contains(id),
              let item = store.item(id), item.enabled,
              let model = OpenPagesStore.shared.active?.model
        else { return }
        askedAboutLoad.insert(id)
        let recent = beats.suffix(5)
        let share = Int(min(100, recent.reduce(0) { $0 + $1.busy } / 500))
        SavedExtensionLog.appendLive(
            place: "Iris",
            message: "Busy \(share)% of the last 50 seconds, with \(recent.reduce(0) { $0 + $1.lines }) log lines: asked whether to turn it off.",
            time: Date(),
            for: id
        )
        model.showNotice(
            String(localized: "\(item.name) keeps the phone busy, which uses battery and warms it."),
            symbol: "puzzlepiece.extension",
            actionTitle: String(localized: "Turn it off"),
            action: { [weak self] in _ = self?.store.setEnabled(false, for: id) },
            secondTitle: String(localized: "Keep it on"),
            secondAction: {}
        )
    }

    // MARK: - Asking and showing

    /// Asks with the page's small notice, never an alert: Allow, or Don't
    /// Allow; letting it fade is a no. No page on screen is a no too.
    private func ask(_ context: WKWebExtensionContext, for lines: [String], answer: @escaping (Bool) -> Void) {
        guard let model = OpenPagesStore.shared.active?.model, !lines.isEmpty else {
            answer(false)
            return
        }
        var answered = false
        let reply: (Bool) -> Void = { allowed in
            guard !answered else { return }
            answered = true
            answer(allowed)
        }
        let list = lines.formatted(.list(type: .and))
        model.showNotice(
            String(localized: "\(name(of: context)) asks to: \(list)"),
            symbol: "puzzlepiece.extension",
            actionTitle: String(localized: "browser.permission.allow"),
            action: { reply(true) },
            secondTitle: String(localized: "browser.permission.deny"),
            secondAction: { reply(false) },
            onIgnore: { reply(false) }
        )
    }

    /// An extension page (its options) over everything, with Done.
    private func present(_ webView: WKWebView, title: String) {
        guard let top = Self.topViewController() else { return }
        let page = WebExtensionPageController(webView: webView)
        page.title = title
        let navigation = UINavigationController(rootViewController: page)
        navigation.modalPresentationStyle = .pageSheet
        top.present(navigation, animated: true)
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
        let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

/// An extension page in a sheet, with a Done button.
@available(iOS 18.4, *)
final class WebExtensionPageController: UIViewController {
    private let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = webView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
    }
}

/// Holds an extension's popup in its sheet, across the sheet's whole width
/// (landscape too), at a zoom that fits the width the popup is made for.
/// WebKit's own popup controller is a child: when the popup closes itself,
/// its dismissal closes the sheet.
@available(iOS 18.4, *)
final class WebExtensionPopupController: UIViewController {
    private let content: UIViewController
    private weak var webView: WKWebView?
    private let size: WebExtensionPopupSize
    /// The popup's own width in CSS pixels; 0 for one that takes whatever
    /// width it's given.
    private var designedWidth: Double = 0
    private var sheetWidth: Double = 0
    private var measuring: Task<Void, Never>?
    private var onClose: (() -> Void)?

    init(content: UIViewController, webView: WKWebView?, size: WebExtensionPopupSize, onClose: @escaping () -> Void) {
        self.content = content
        self.webView = webView
        self.size = size
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        addChild(content)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content.view)
        NSLayoutConstraint.activate([
            content.view.topAnchor.constraint(equalTo: view.topAnchor),
            content.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            content.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])
        content.didMove(toParent: self)
        // Popups often draw their content a moment after they load.
        measuring = Task { [weak self] in
            for delay in [0.15, 0.5, 1.0, 2.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                await self.measure()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // WebKit's controller may keep the web view at the popup's own
        // size; it takes the whole sheet instead.
        if let webView, webView.superview === content.view, webView.translatesAutoresizingMaskIntoConstraints,
           webView.frame != content.view.bounds {
            webView.frame = content.view.bounds
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        let width = Double(content.view.bounds.width)
        if width > 0, abs(width - sheetWidth) > 0.5 {
            sheetWidth = width
            fit()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        measuring?.cancel()
        // Gone for good (swiped down, or closed by the extension), not just
        // covered by something else.
        if isBeingDismissed || presentingViewController == nil {
            let close = onClose
            onClose = nil
            close?()
        }
    }

    /// With Z-Browser's own popup styles set aside: the popup's body width
    /// and how wide its content runs.
    private static let measureScript = """
    (function () {
      var link = document.querySelector('link[href="/\(ExtensionCompatLayer.popupStyleName)"]');
      var fill = document.getElementById("zbrowser-popup-fill");
      if (link) link.disabled = true;
      if (fill) fill.disabled = true;
      var d = document.documentElement, b = document.body;
      var body = b ? b.getBoundingClientRect().width : 0;
      var overflow = Math.max(d.scrollWidth, b ? b.scrollWidth : 0);
      if (link) link.disabled = false;
      if (fill) fill.disabled = false;
      return { body: body, overflow: overflow };
    })()
    """

    private func measure() async {
        guard let webView,
              let values = (try? await webView.evaluateJavaScript(Self.measureScript, in: nil, contentWorld: .page))
                as? [String: Any],
              let body = (values["body"] as? NSNumber)?.doubleValue,
              let overflow = (values["overflow"] as? NSNumber)?.doubleValue,
              sheetWidth > 0
        else { return }
        // The page's width in CSS pixels, from the sheet's: the page itself
        // may widen to the content while it's measured.
        let page = sheetWidth / Double(webView.pageZoom)
        let designed: Double
        if max(body, overflow) > page + 1 {
            designed = max(body, overflow)
        } else if webView.pageZoom < 0.999 {
            // Scaled to its own width already, it fits the page exactly.
            return
        } else if body > 0, body < page - 1 {
            designed = body
        } else {
            designed = 0
        }
        guard abs(designed - designedWidth) > 0.5 else { return }
        designedWidth = designed
        fit()
    }

    /// Zooms the page so the popup's layout is as wide as `size` asks, and
    /// fits the popup to that width when it's made for another: stretched
    /// across a wider sheet, or narrowed to the layout chosen.
    private func fit() {
        guard let webView, sheetWidth > 0 else { return }
        var zoom = 1.0
        if designedWidth > sheetWidth {
            switch size {
            case .fit: zoom = sheetWidth / min(designedWidth, WebExtensionPopupSize.widestLayout)
            case .designed: zoom = sheetWidth / designedWidth
            case .full: zoom = 1
            }
        }
        zoom = min(1, max(0.3, zoom))
        if abs(Double(webView.pageZoom) - zoom) > 0.005 {
            webView.pageZoom = CGFloat(zoom)
        }
        let layoutWidth = sheetWidth / zoom
        let refit = size != .designed && designedWidth > 0 && abs(designedWidth - layoutWidth) > 1
        webView.evaluateJavaScript(Self.fillScript(refit), completionHandler: nil)
    }

    /// Fits the page to the width it's laid out at, or stops. `--popup-width`
    /// is what some popups (Proton Pass's) size their layout by.
    private static func fillScript(_ on: Bool) -> String {
        """
        (function () {
          var s = document.getElementById("zbrowser-popup-fill");
          if (!\(on ? "true" : "false")) { if (s) s.remove(); return; }
          if (!s) { s = document.createElement("style"); s.id = "zbrowser-popup-fill"; }
          s.textContent = "html, body { width: 100% !important; min-width: 0 !important; max-width: none !important; } :root { --popup-width: 100% !important; }";
          (document.head || document.documentElement).appendChild(s);
        })()
        """
    }
}

/// One of Z-Browser's pages, as extensions see a tab. Looked up by the
/// page's id each time, so a page that sleeps and wakes stays the same tab.
@available(iOS 18.4, *)
@MainActor
final class WebExtensionTab: NSObject, WKWebExtensionTab {
    let pageID: String
    private weak var host: WebExtensionHost?

    init(pageID: String, host: WebExtensionHost) {
        self.pageID = pageID
        self.host = host
    }

    private var page: OpenPage? { OpenPagesStore.shared.page(pageID) }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        guard let page else { return nil }
        return host?.window(isPrivate: page.model.isPrivate)
    }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        guard let page else { return NSNotFound }
        let siblings = OpenPagesStore.shared.allPages.filter { $0.model.isPrivate == page.model.isPrivate }
        return siblings.firstIndex { $0.id == pageID } ?? NSNotFound
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? {
        page?.model.webView
    }

    func title(for context: WKWebExtensionContext) -> String? {
        page?.model.pageTitle
    }

    func url(for context: WKWebExtensionContext) -> URL? {
        page?.model.pageURL
    }

    func isSelected(for context: WKWebExtensionContext) -> Bool {
        OpenPagesStore.shared.activeID == pageID
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        page?.model.load(url: url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        page?.model.reload()
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        page?.model.goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        page?.model.goForward()
        completionHandler(nil)
    }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        OpenPagesStore.shared.activate(pageID)
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        OpenPagesStore.shared.close(pageID)
        completionHandler(nil)
    }
}

/// Z-Browser's normal tabs, or its private ones, as extensions see a window.
@available(iOS 18.4, *)
@MainActor
final class WebExtensionWindow: NSObject, WKWebExtensionWindow {
    let isPrivateWindow: Bool
    private weak var host: WebExtensionHost?

    init(isPrivate: Bool, host: WebExtensionHost) {
        isPrivateWindow = isPrivate
        self.host = host
    }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        host?.tabs(isPrivate: isPrivateWindow) ?? []
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        host?.activeTab(isPrivate: isPrivateWindow)
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool {
        isPrivateWindow
    }
}
