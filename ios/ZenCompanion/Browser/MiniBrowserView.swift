import SwiftUI
import WebKit

/// In-app mini-browser. The page stays full-bleed behind the floating glass
/// bar, but its layout viewport ends above the bar while the bar is up, so
/// page content is never trapped under the glass.
/// The open menu and the address composer draw over the page, so the page
/// itself does not move. The address composer keeps running down to the
/// screen bottom, behind the keys (`MiniBrowserChrome`). A field on the page
/// does not lift that bar: the keys cover it, and a checkmark above them
/// closes the keyboard.
struct MiniBrowserView: View {
    /// The open pages. The view shows the active one and owns none of them.
    let pages: OpenPagesStore
    let space: ZenSpace
    let allSpaces: [ZenSpace]
    /// Whether a save here may write a normal tab. Comes from the synced
    /// browser's capability, like the share sheet.
    var allowsNormalTabs = false
    /// Whether saving into a space is offered at all. Signed out the pin
    /// control is hidden and no save can be started.
    var canSave = true
    var onDismiss: () -> Void
    /// The app's settings, from the gear in the overview's row.
    var onOpenSettings: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var privateTabs = PrivateTabsSettings.shared
    /// Stands in for the frame between the last page going and the cover closing.
    @State private var placeholder = MiniBrowserModel(initialURL: nil)
    /// The native address field owns the real first responder; this mirrors it
    /// so the chrome can react (composer, keyboard, selection).
    @State private var isAddressFocused = false
    /// Composer is up. Separate from focus so the text field is created
    /// before it becomes first responder, and removed only after it resigns.
    @State private var editingAddress = false
    /// First-frame search chrome when opened from the search pill, so the
    /// sheet never animates unfocused → focused (X button, toolbar, alignment).
    @State private var startsInSearch: Bool
    /// Chrome springs stay off while the sheet presents, so the address bar
    /// rides the sheet instead of running a second animation.
    @State private var animateAddressChrome = false
    /// Distance from the screen bottom to the top of the keyboard.
    @State private var keyboardOverlap: CGFloat = 0
    /// Home-indicator inset. The plate fills it; the buttons sit above it.
    @State private var safeBottom: CGFloat = Self.windowSafeBottom()
    /// The overview is up, over the page and the chrome.
    @State private var showOverview: Bool
    @State private var confirmCloseAll = false
    /// The dock shows the overview's controls.
    @State private var overviewControls: Bool
    /// How far the deck has come in: 0 is only the page, 1 is the whole deck.
    @State private var overviewReveal: CGFloat
    /// The live page on its way between full screen and its card.
    @State private var pagePose = PageCardPose.identity
    /// The page is above the deck, moving with the finger or landing on its card.
    @State private var pageFloats = false
    /// How far a private page's cover has come over it in the move: faded in
    /// as the page lifts off, out again if it goes back.
    @State private var privateCoverFade: Double = 0
    /// A private card opened from the deck: its cover stays over the page
    /// once the card has gone, and fades away into it.
    @State private var privateCoverHolds = false
    @State private var chromeFade: CGFloat = 1
    /// The pull has let go for the overview; the bar takes no new one.
    @State private var committingPull = false
    @State private var pullPassedPoint = false
    /// Every move of the overview takes a new number. A move that finishes
    /// after another has started finds its number gone and leaves things alone.
    @State private var transitionEpoch = 0
    /// The deck's cards above the page's own; see `OpenPagesOverview`.
    @State private var aheadReveal: CGFloat = 1
    /// How far the overview's grid is scrolled.
    @State private var gridScroll = GridScrollPosition()
    /// A new page from the deck: its address field waits until it has flown in.
    @State private var holdsNewPageSearch = false
    /// A new page is flying in but not made yet: making its web view holds
    /// the main thread, so it waits until the flight has covered the screen.
    /// Until then the page host shows only the blank surface.
    /// Its address, and the transition it flies in.
    @State private var pendingNewPage: PendingNewPage?
    private var newPageAwaitsOpen: Bool { pendingNewPage != nil }
    /// The new page's surface is on its way, from this rect (on screen).
    @State private var newPageFlying = false
    @State private var newPageFlightStart: CGRect = .zero

    private struct PendingNewPage {
        let epoch: Int
        let url: URL?
    }
    /// A new deck each time the page leaves for it, with the order fresh.
    @State private var deckGeneration = 0
    /// The card growing back into its page, and how far it has got.
    @State private var expandingCardID: String?
    @State private var cardExpansion: CGFloat = 0
    /// The browser's own history is up. It belongs to the browser, not to a
    /// page: the overview has no page behind it when it is opened from home.
    @State private var historyShown = false
    /// The browser's downloads: it belongs to the browser, not to a page, so
    /// the capsule shows on whichever page is in front.
    @State private var downloads = BrowserDownloads.shared
    /// The card the live page stands in for; it shows once the page lands.
    @State private var hiddenCardID: String?
    /// The overview is on its way out for a new page and shows no changes.
    @State private var overviewHoldsCards = false
    @State private var pageFrame: CGRect = .zero
    /// The overview's + on screen; a new page grows out of it.
    @State private var newPageButtonFrame: CGRect = .zero
    /// The neighbours sit beside the page while the address bar is swiped.
    @State private var peeking = false
    /// The swipe heads past the last page, towards a new one. Stays set until
    /// the page has settled, so the way back animates too.
    @State private var revealingNewPage = false
    @AppStorage(SidewaysPageEdges.key) private var pageBehindIsland = SidewaysPageEdges.defaultBehindIsland
    /// Set once the browser is closing, so a second tap cannot close it twice.
    @State private var leaving = false
    /// How far the address bar swipe has moved the page.
    /// How far the page is swiped towards its neighbour. An object, read only
    /// by the few views that move with it: the browser itself is not built
    /// again on every frame of the finger. See `PageSwipeOffset`.
    @State private var swipe = PageSwipeOffset()
    /// Raindrop bookmarks, from the overview's ☁.
    @State private var showBookmarks = false
    @State private var showDownloads = false
    /// The ☰ menu's Send to Device.
    @State private var sendTarget: SendTabTarget?
    /// The bars are away and the page has the whole screen; a small button
    /// in the corner brings them back.
    @State private var fullscreen = false
    /// Bumped by each right-edge swipe in fullscreen: the exit button slides back.
    @State private var exitButtonReveals = 0
    /// Bumped by each left-edge swipe in fullscreen: the record button slides in.
    @State private var recordButtonReveals = 0
    private var pageSwipe: CGFloat {
        get { swipe.x }
        nonmutating set { swipe.x = newValue }
    }
    @State private var paneWidth: CGFloat = 0

    init(
        pages: OpenPagesStore,
        space: ZenSpace,
        allSpaces: [ZenSpace],
        allowsNormalTabs: Bool = false,
        canSave: Bool = true,
        startsInOverview: Bool = false,
        onDismiss: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void = {}
    ) {
        self.pages = pages
        self.space = space
        self.allSpaces = allSpaces
        self.allowsNormalTabs = allowsNormalTabs
        self.canSave = canSave
        self.onDismiss = onDismiss
        self.onOpenSettings = onOpenSettings
        _startsInSearch = State(initialValue: pages.active?.model.opensWithSearch ?? false)
        _showOverview = State(initialValue: startsInOverview)
        // From home it comes up with the cover, like the browser does.
        _overviewControls = State(initialValue: startsInOverview)
        _overviewReveal = State(initialValue: startsInOverview ? 1 : 0)
    }

    /// The page on screen.
    private var model: MiniBrowserModel { pages.active?.model ?? placeholder }

    /// Keyboard focus, the tap that opens the composer, or the search-open first paint.
    private var addressEditing: Bool { editingAddress || isAddressFocused || startsInSearch }

    /// The bar rides above the keyboard while the address is edited, so the
    /// text being typed stays visible. Otherwise it sits on the screen bottom.
    /// The dock leaves before the keyboard has moved, so the bar holds its
    /// place until the keyboard reaches it: it goes up in one move, never
    /// down first.
    private var chromeBottomInset: CGFloat {
        guard addressEditing else { return chromeBottomPadding }
        return max(chromeBottomPadding, keyboardOverlap + 10)
    }

    /// Air between the controls and the physical bottom. The home indicator
    /// occupies the bottom of the safe area; the controls sit just above it.
    private var chromeBottomPadding: CGFloat {
        max(8, safeBottom - 14)
    }

    /// The bar tucks away while the page scrolls down and returns on the way
    /// up. Anything layered over the page keeps it in place: editing the
    /// address, the menu, a toast or pin banner, an error panel, the reader, a
    /// site dialog, and the keyboard. Android's `barVisible` keeps the bar for
    /// the same overlays (it has no in-page keyboard case: the chrome waits
    /// behind the keys there).
    private var barCollapsed: Bool {
        guard model.scrollHidesBar,
              !showOverview,
              !addressEditing,
              !model.menuExpanded,
              model.pinNotice == nil,
              !downloads.hasCapsuleTasks,
              model.pageError == nil,
              model.readerArticle == nil,
              model.dialogs.isEmpty,
              keyboardOverlap == 0 else { return false }
        return true
    }

    /// Out of sight: scrolled away, or the find bar stands in for it, which
    /// would otherwise stack on top of the browser's own bar.
    private var chromeHidden: Bool {
        barCollapsed || (model.findBarShown && !showOverview) || fullscreenShown
    }

    /// Fullscreen applies to a page on screen, not to the overview.
    private var fullscreenShown: Bool {
        fullscreen && !showOverview && pages.active != nil
    }

    private var privateChrome: Bool { model.isPrivate && !overviewControls }

    private var barMotion: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.86)
    }

    /// A page without a theme color takes the app's normal background, so the
    /// browser starts on the same surface as the Settings sheet. The web view
    /// paints its own page over it.
    private var defaultBackground: Color {
        Palette.background(scheme)
    }

    /// The page's own color, or the error panel's while it covers the page:
    /// the failed load leaves the previous page's color behind.
    private var sheetBackground: Color { pageColor(of: model) }

    private func pageColor(of page: MiniBrowserModel) -> Color {
        if page.pageError != nil { return Palette.background(pageScheme(page)) }
        return page.themeColor ?? Palette.background(pageScheme(page))
    }

    /// A private page is dark, whatever the system says.
    private func pageScheme(_ page: MiniBrowserModel) -> ColorScheme {
        page.isPrivate ? .dark : scheme
    }

    /// The bar's surface: the page's own color, nudged a touch darker or
    /// lighter so the plate is visible against it while still reading as the
    /// site's color. Without a theme color, the system background is nudged.
    private var barBackground: Color {
        (model.themeColor ?? Palette.background(pageScheme(model))).nudgedForBar() ?? sheetBackground
    }

    /// The bar is nearly the page's color, so the page decides whether the
    /// controls must be light or dark — not the system theme.
    private var barScheme: ColorScheme {
        barBackground.isDarkBackground ? .dark : .light
    }

    /// The floating bar and dock, over the page, the overview and the
    /// picture flying between them.
    private var chrome: some View {
        // Hung from an empty layer: with the keyboard up and a full list of
        // suggestions the column is taller than the screen, and laid out as a
        // sibling it would stretch the whole browser, page and bar with it.
        Color.clear.overlay(alignment: .bottom) {
            MiniBrowserChrome(
                model: model,
                pages: pages,
                space: space,
                allSpaces: allSpaces,
                canSave: canSave,
                onToggleMenu: { model.toggleMenu() },
                onClose: { leaveBrowser() },
                addressEditing: addressEditing,
                onPickSuggestion: pickSuggestion,
                onPickVisit: pickVisit,
                onOpenPages: openOverview,
                overviewShown: overviewControls,
                onNewPage: { openNewPage() },
                onNewPageButtonFrame: { newPageButtonFrame = $0 },
                onOpenHistory: openHistory,
                onCloseAll: { confirmCloseAll = true },
                onDone: {
                    // After a switch of section no page is on screen yet:
                    // the one used last in this section comes back.
                    if let page = pages.active ?? pages.recencyOrder.last {
                        closeOverview(to: page)
                    } else {
                        openNewPage()
                    }
                },
                onOpenSettings: onOpenSettings,
                onOpenBookmarks: { showBookmarks = true },
                onOpenDownloads: { showDownloads = true },
                onSendToDevice: { sendTarget = $0 },
                onSwitchSection: switchSection(toPrivate:),
                sideways: sideways,
                overviewColumnHeight: overviewColumnHeight,
                navBar: {
                    MiniBrowserTopBar(
                        model: model,
                        page: pages.active,
                        pages: pages,
                        addressEditing: addressEditing,
                        isAddressFocused: $isAddressFocused,
                        swipeOffset: Binding(get: { swipe.x }, set: { swipe.x = $0 }),
                        pageSpan: paneWidth + PageHostView.pageGap,
                        onBeginAddressEdit: beginAddressEditing,
                        onCancel: cancelAddressEditing,
                        onSubmit: submitAddress,
                        onReturnToOpener: returnToOpener,
                        onSwipeStart: beginSwipe,
                        onSwipeEnd: finishSwipe,
                        onPullStart: beginPagePull,
                        onPullChange: updatePagePull,
                        onPullEnd: endPagePull,
                        onToggleMenu: { model.toggleMenu() },
                        onFullscreen: { fullscreen = true }
                    )
                }
            )
            // Page translation borrows Apple's session through the view.
            .modifier(PageTranslationTask(model: model))
            // On a wide display (iPad, the open iPhone Duo, an iPhone held
            // sideways) the bar keeps a width the thumbs can span, centred,
            // instead of running from edge to edge: the chrome sees to it,
            // since sideways the overview's buttons stand at the right edge.
            .padding(.horizontal, 16)
            .padding(.bottom, chromeBottomInset + (overviewControls ? MiniBrowserChromeMetrics.overviewDockLift : 0))
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: overviewControls)
            // The page menu belongs to the page: the overview closes it, so
            // it isn't still open, or opening, when the page comes back.
            .onChange(of: overviewControls) { _, shown in
                if shown { model.collapseMenu() }
            }
            .frame(maxWidth: .infinity)
            .offset(y: chromeHidden ? 220 : 0)
            // The bar stays where it is while the page is pulled: the overview's
            // controls are separate buttons, so they only fade, never ride.
            // With nothing left to show, the cover is on its way out.
            .opacity(chromeHidden || (pages.active == nil && !showOverview) ? 0 : Double(chromeFade))
            .allowsHitTesting(!committingPull && !chromeHidden)
            .accessibilityHidden(chromeHidden)
        }
    }

    /// The page and what rides with it (the new-page peek, the reader, its
    /// covers and the menu's scrim), out of `body` so older compilers
    /// can type-check it.
    private var pageLayer: some View {
        ZStack {
            if revealingNewPage {
                newPagePeek
            }

            ZStack {
                // A new page is still blank while it flies in. Its own
                // surface fills the card, so the deck behind it does
                // not show through the empty web view.
                if holdsNewPageSearch {
                    ZStack {
                        RoundedRectangle(cornerRadius: pagePose.corner, style: .continuous)
                            .fill(defaultBackground)
                        RoundedRectangle(cornerRadius: pagePose.corner, style: .continuous)
                            .fill(Palette.lift(scheme))
                    }
                    .glassRim(cornerRadius: pagePose.corner)
                    .frame(height: visiblePageHeight)
                    .frame(maxHeight: .infinity, alignment: .top)
                }

                webPane
                    .overlay {
                        if let error = model.pageError {
                            errorPanel(error)
                        } else if model.isPrivate, model.opensWithSearch, !holdsNewPageSearch {
                            incognitoNote
                        }
                    }
                    // The page under the flight is still the old one.
                    .opacity(newPageAwaitsOpen ? 0 : 1)

                if let article = model.readerArticle, !newPageAwaitsOpen {
                    ReaderView(
                        article: article,
                        scheme: scheme,
                        bottomClearance: pageBottomClearance
                    ) {
                        model.closeReader()
                    }
                    .transition(.opacity)
                }
            }
            .overlay {
                // On its way to its card the page already is the
                // card: the site never shows in the move, nor does
                // an article open in the reader over it.
                if Self.coversPrivatePagesInFlight, model.isPrivate, pageFloats || privateCoverHolds {
                    PrivatePageCover()
                        // The page's own outline, corner for corner,
                        // so nothing shows past it.
                        .clipShape(floatingPageShape)
                        .opacity(privateCoverFade)
                        .allowsHitTesting(false)
                }
            }
            .background(revealingNewPage || pageFloats ? Color.clear : sheetBackground)
            .background(alignment: .top) { floatingPageShadow }
            .overlay {
                // A tap on the page while it lands takes it back.
                if committingPull {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { returnPage() }
                }
            }
            .modifier(PageSwipeShift(swipe: swipe))
            .scaleEffect(pagePose.scale, anchor: .bottom)
            .offset(x: pagePose.x, y: pagePose.y)

            if model.menuExpanded {
                // UIKit scrim, not a SwiftUI tap gesture. A SwiftUI
                // gesture left on top of the web view kept eating
                // touches after the menu closed.
                PageDismissScrim {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        model.collapseMenu()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(Text("browser.close_menu"))
                .accessibilityAddTraits(.isButton)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            // Turned sideways or back: the home indicator's strip
            // changes height with it.
            if $0.size != pageFrame.size { safeBottom = Self.windowSafeBottom() }
            pageFrame = $0
            paneWidth = $0.width
        }
        .zIndex(pageFloats ? 2 : 0)
    }

    /// Bottom to top: the page, the overview, the picture flying between
    /// them, and the chrome.
    private var layers: some View {
        ZStack {
            pageLayer

            if showOverview {
                overview
                    .id(deckGeneration)
                    .allowsHitTesting(expandingCardID == nil && !overviewHoldsCards)
                    .zIndex(1)
            }

            if let notice = model.pinNotice {
                pinNoticeToast(notice)
                    .frame(maxWidth: MiniBrowserChromeMetrics.maxWidth)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 84)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .environment(\.colorScheme, barScheme)
                    .zIndex(5)
            }

            if fullscreenShown, model.videoFullscreen || sideways {
                // Sideways the page stops short of the screen's edge,
                // where its own edge swipe can't start: this strip, at
                // the very edge, brings the exit button back instead.
                Color.clear
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                        if value.translation.width < -20 { exitButtonReveals += 1 }
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .ignoresSafeArea()
                    // The exit button itself stays reachable to VoiceOver.
                    .accessibilityHidden(true)
                    .zIndex(6.9)
            }

            if fullscreenShown, model.videoFullscreen || sideways {
                // The same strip on the left edge: a swipe right brings
                // the record button.
                Color.clear
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                        if value.translation.width > 20 { recordButtonReveals += 1 }
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .zIndex(6.9)
            }

            if fullscreenShown {
                FullscreenRecordButton(reveals: recordButtonReveals) {
                    if ScreenRecording.shared.isRecording {
                        ScreenRecording.shared.stop { [model] in model.showNotice($0, symbol: "record.circle") }
                    } else {
                        ScreenRecording.shared.isChoosingArea = true
                    }
                }
                .padding(.top, max(90, screenSize.height * 0.3))
                .padding(.leading, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.colorScheme, barScheme)
                .transition(.opacity)
                .zIndex(7)
            }

            if fullscreenShown {
                // A third of the way down the right edge: in reach of the
                // thumb that swipes it back, and clear of the sheet's top
                // strip, which keeps taps for itself.
                FullscreenExitButton(reveals: exitButtonReveals) { fullscreen = false }
                    .padding(.top, max(90, screenSize.height * 0.3))
                    .padding(.trailing, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .environment(\.colorScheme, barScheme)
                    .transition(.opacity)
                    .zIndex(7)
            }

            if downloads.hasCapsuleTasks {
                DownloadCapsuleView(shadowScheme: scheme) { showDownloads = true }
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.95)),
                        removal: .move(edge: .bottom).combined(with: .opacity)
                    ))
                    .frame(maxWidth: MiniBrowserChromeMetrics.maxWidth)
                    .padding(.horizontal, 20)
                    .padding(.bottom, model.pinNotice == nil ? 84 : 148)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .environment(\.colorScheme, barScheme)
                    .zIndex(5)
            }

            // Over the page, under every control.
            RingLightOverlay(hidden: showOverview)
                .zIndex(4)
            // Both pills step aside while the menu is open over them.
            RingLightPill(hidden: showOverview || model.menuExpanded)
                .environment(\.colorScheme, barScheme)
                .zIndex(6.5)
            BackFlashPill(model: pages.active?.model, hidden: showOverview || model.menuExpanded)
                .environment(\.colorScheme, barScheme)
                .zIndex(6.5)
            // In fullscreen the page has the screen; a swipe in from the
            // left edge brings the record button, with the time, instead.
            ScreenRecordingPill(hidden: model.menuExpanded || fullscreenShown) {
                ScreenRecording.shared.stop { [model] in model.showNotice($0, symbol: "record.circle") }
            }
            .zIndex(6.6)
            ScreenRecordingAreaPicker { area in
                // A moment for the picker to leave the screen first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [model] in
                    ScreenRecording.shared.start(area: area, page: model.webView) { model.showNotice($0) }
                }
            }
            .zIndex(11)

            newPageFlightLayer
                .zIndex(5.5)

            chrome
                // Private pages wear the dark chrome, with the system's
                // own white for its glyphs; the overview keeps the app's look.
                .environment(\.colorScheme, privateChrome ? .dark : scheme)
                .environment(\.browserInk, privateChrome ? .white : nil)
                .zIndex(6)

            // The private section behind its lock, and out of the app
            // switcher's picture while the lock is on.
            if privateSectionCovered {
                PrivateTabsLockCover(
                    onUnlock: { Task { _ = await privateTabs.unlock() } },
                    onLeave: { switchSection(toPrivate: false) }
                )
                .transition(.opacity)
                // Above the recording area picker too.
                .zIndex(12)
            }
        }
    }

    /// The layers and what follows them as the page changes, apart from
    /// `body`: older compilers can't type-check it all as one.
    private var stage: some View {
        layers
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .animation(.easeOut(duration: 0.2), value: privateSectionCovered)
        .onChange(of: privateSectionCovered) { _, covered in
            if covered { ScreenRecording.shared.isChoosingArea = false }
        }
        .onChange(of: scenePhase) { _, phase in
            privateTabs.sceneChanged(to: phase)
            askToUnlockIfNeeded()
            if phase != .active { RingLight.shared.turnOff() }
            // iOS pauses an app's own recording in the background: it
            // ends there and is saved.
            if phase == .background {
                ScreenRecording.shared.stop { [model] in model.showNotice($0, symbol: "record.circle") }
            }
            if phase == .background { HistoryAutoDelete.clean(keepingOpen: pages.allPages.map(\.url)) }
        }
        // The ring and the flash button are for the page on screen only.
        .onChange(of: showOverview) { _, shown in
            if shown {
                RingLight.shared.turnOff()
                BackFlash.shared.showsPill = false
                model.exitVideoFullscreen()
            }
        }
        // A video's fullscreen is the browser's own, with its exit
        // button; it may turn the iPhone sideways.
        .onChange(of: model.videoFullscreen) { _, on in
            if fullscreen != on { withAnimation(barMotion) { fullscreen = on } }
            PageFullscreenOrientation.shared.fullscreenChanged(on)
        }
        .onChange(of: fullscreen) { _, on in
            if !on { model.exitVideoFullscreen() }
        }
        .background {
            ZStack {
                sheetBackground
                // The status bar goes dark with the private page's cover.
                if Self.coversPrivatePagesInFlight, model.isPrivate, pageFloats || privateCoverHolds {
                    Palette.background(.dark).opacity(privateCoverFade)
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: transitionEpoch) { _, epoch in
            // Something else cut the flight short: the page asked for is
            // still made, at once.
            if let pending = pendingNewPage, pending.epoch != epoch {
                openPendingNewPage()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { newPageFlying = false }
            }
        }
        .onChange(of: pageFloats) { _, floats in
            guard !floats, !privateCoverHolds else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { privateCoverFade = 0 }
        }
        // A video in fullscreen reaches every edge: sideways, the safe
        // areas left and right were black bars beside the picture.
    }

    /// Bottom to top: the page, the overview, the picture flying between them,
    /// and the chrome. The dock stays on top of it all, so a page zooming into
    /// its card passes under the buttons, never over them.
    var body: some View {
        NavigationStack {
            stage
            .ignoresSafeArea(edges: model.videoFullscreen ? .all : .bottom)
            .ignoresSafeArea(.keyboard)
            .presentationBackground(pages.active == nil ? Palette.background(scheme) : barBackground)
            .modifier(BrowserDialogPresenter(model: model))
            .modifier(BrowserHistoryPresenter(isPresented: $historyShown, onOpen: openVisit))
            .confirmationDialog(
                Text("kept.close_all_title"),
                isPresented: $confirmCloseAll,
                titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    withAnimation(.spring(duration: 0.3, bounce: 0)) { pages.closeAll() }
                } label: {
                    Text("kept.close_all")
                }
            } message: {
                Text("kept.close_all_message")
            }
            // A hardware keyboard's shortcuts, as in Safari on iPad. Holding ⌘
            // lists them.
            .background { keyCommands }
            .sheet(item: $sendTarget) { SendToDeviceSheet(target: $0) }
            // A userscript to look at before it's installed.
            .sheet(item: Binding(
                get: { model.userScriptReview },
                set: { model.userScriptReview = $0 }
            )) { draft in
                UserScriptReviewView(draft: draft, scheme: scheme) {
                    model.installReviewedUserScript(draft)
                } cancel: {
                    model.userScriptReview = nil
                }
            }
            .sheet(isPresented: $showDownloads) {
                DownloadsPanel { url in
                    showDownloads = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        openNewPage(url: url)
                    }
                }
            }
            // The page's videos and file links, to download.
            .sheet(isPresented: Binding(
                get: { model.showsPageMedia },
                set: { model.showsPageMedia = $0 }
            )) {
                PageMediaSheet(model: model)
            }
            .sheet(isPresented: $showBookmarks) {
                // The sheet goes first, then the bookmark flies in as a new page.
                RaindropBookmarksSheet { url in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        openNewPage(url: url)
                    }
                }
            }
            .modifier(PageSwipeWatch(swipe: swipe) { offset in
                if offset < 0, pages.neighbours.next == nil, !revealingNewPage { revealingNewPage = true }
            })
            .onChange(of: pages.activeID) { _, id in
                RingLight.shared.turnOff()
                BackFlash.shared.showsPill = false
                guard id != nil else {
                    // The overview stays up empty, like Safari's. Anywhere
                    // else the browser is the app's main screen, so the last
                    // page closing leaves a new blank page, not the sidebar.
                    if !showOverview { pages.open(url: nil) }
                    return
                }
                activePageChanged()
            }
            .onDisappear {
                RingLight.shared.turnOff()
                BackFlash.shared.showsPill = false
                // The browser steps aside for the sidebar: every page stays
                // open and the active one stays active for the way back.
                pages.suspend()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                let overlap = Self.keyboardOverlap(from: note)
                // While the address field is focused, a frame that reports the
                // keyboard gone is a transient (predictive bar, dictation, a
                // hardware keyboard taking over). Dropping the composer to the
                // dock and springing it back is what made it jump under the
                // finger while typing.
                guard !(isAddressFocused && overlap == 0 && keyboardOverlap > 0) else { return }
                if overlap > 0 || keyboardOverlap > 0 { model.setScrollHidesBar(false) }
                withAnimation(Self.keyboardAnimation(from: note)) {
                    keyboardOverlap = overlap
                }
            }
            .animation(
                animateAddressChrome ? .spring(response: 0.35, dampingFraction: 0.85) : nil,
                value: addressEditing
            )
            .animation(barMotion, value: barCollapsed)
            .animation(barMotion, value: model.findBarShown)
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: model.pinNotice != nil)
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: downloads.hasCapsuleTasks)
            .animation(barMotion, value: fullscreen)
            .statusBarHidden(fullscreenShown)
            .persistentSystemOverlays(fullscreenShown ? .hidden : .automatic)
            .animation(.easeInOut(duration: 0.25), value: model.themeColor)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .tint(Palette.ink(scheme))
            .onAppear {
                safeBottom = Self.windowSafeBottom()
                // Opened from home for the overview, no page has asked for this.
                if pages.active != nil, model.opensWithSearch {
                    isAddressFocused = true
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    animateAddressChrome = true
                }
            }
            .onChange(of: model.currentURL) { _, newURL in
                model.currentURLDidChange(newURL, isAddressFocused: isAddressFocused)
            }
            .onChange(of: model.failedURL) { _, _ in
                model.pageErrorDidChange(isAddressFocused: isAddressFocused)
            }
            .onChange(of: model.pinNotice) { _, notice in
                // The refusal toast sits above the collapsed bar. An open
                // sheet would cover it, so a notice closes the menu.
                guard notice != nil, model.menuExpanded else { return }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                    model.collapseMenu()
                }
            }
            .onChange(of: isAddressFocused) { _, focused in
                if focused {
                    model.collapseMenu()
                } else {
                    // Resign first. Remove the field and restore the short
                    // label only after that update, so the text write cannot
                    // hit a live editor.
                    DispatchQueue.main.async {
                        guard !isAddressFocused else { return }
                        editingAddress = false
                        startsInSearch = false
                        DispatchQueue.main.async {
                            guard !isAddressFocused else { return }
                            model.restoreAddressDisplay()
                        }
                    }
                }
            }
        }
    }

    private var overview: some View {
        OpenPagesOverview(
            pages: pages,
            spaces: allSpaces,
            saveKind: allowsNormalTabs ? model.saveKind : .pinned,
            hiddenCardID: hiddenCardID,
            expandingCardID: expandingCardID,
            expansion: cardExpansion,
            // While a new page waits to be made, the active one is still an old
            // page, whose card stays.
            excludedCardID: overviewHoldsCards && !newPageAwaitsOpen ? pages.activeID : nil,
            reveal: overviewReveal,
            topInset: pageFrame.minY,
            bottomClearance: overviewBottomClearance,
            position: gridScroll,
            onOpen: closeOverview(to:),
            onOpenEssential: openEssential
        )
    }

    /// Private pages used to fly to a dark card that hid the site. With their
    /// own section (behind its lock), their cards show the page like any
    /// other, so the page flies as itself.
    private static let coversPrivatePagesInFlight = false

    /// An iPhone held sideways: the overview's Essentials and buttons stand
    /// as columns beside the cards, and the address bar grows a little.
    private var sideways: Bool { SidewaysLayout.applies(to: screenSize) }

    /// Sideways, how tall the overview's column of buttons may be: from a
    /// little under the top of the screen down to where the bar sits.
    private var overviewColumnHeight: CGFloat {
        screenSize.height - pageFrame.minY - PageGridGeometry.topGap
            - chromeBottomInset - MiniBrowserChromeMetrics.overviewDockLift
    }

    /// The overview's buttons and section switch, which the grid scrolls clear of.
    /// Sideways they stand beside the cards instead, which only keep clear
    /// of the bottom edge.
    private var overviewBottomClearance: CGFloat {
        if sideways { return chromeBottomPadding + 10 }
        return MiniBrowserChromeMetrics.overviewDockHeight + MiniBrowserChromeMetrics.overviewDockLift
            + MiniBrowserChromeMetrics.overviewSectionHeight + MiniBrowserChromeMetrics.overviewSectionSpacing
            + chromeBottomPadding + 10
    }

    /// The grid as the overview lays it out, for the page's flights.
    private func gridGeometry(count: Int? = nil) -> PageGridGeometry {
        .overview(
            screen: screenSize,
            count: count ?? pages.pages.count,
            topInset: pageFrame.minY,
            bottomClearance: overviewBottomClearance,
            essentialsShown: !pages.showsPrivate && !BrowserEssentials.shared.items.isEmpty,
            // The overview's fold, so the page lands where the card really is.
            fold: gridScroll.fold
        )
    }

    /// Scrolls the grid so the page on screen (or the newest) is in view,
    /// before the page flies to its card.
    private func scrollGridToActivePage() {
        guard screenSize.width > 0 else { return }
        gridScroll.offset = gridGeometry().scroll(showing: activeDeckIndex)
    }

    /// A card's pose for the page: where the page has to be to lie on it.
    private func pose(for card: CGRect) -> PageCardPose {
        let scale = card.width / screenSize.width
        let top = pageFrame.minY
        let content = max(1, screenSize.height - top)
        // Scaled about its bottom, the page's top lands at
        // height - scale * (height - top) + y; it has to land on the card's.
        return PageCardPose(
            x: card.midX - screenSize.width / 2,
            y: card.minY - screenSize.height + scale * content,
            scale: scale,
            corner: PageGridGeometry.cornerRadius / scale,
            visible: min(1, card.height / scale / content)
        )
    }

    /// Height of the page that shows for the pose: its visible share. The
    /// page's own frame starts under the status bar, as a card does.
    private var visiblePageHeight: CGFloat {
        pageFrame.height * pagePose.visible
    }

    /// The flying page's outline: its bottom corners round with the card, its
    /// top ones only as it nears the card's size, as the web view clips them.
    private var floatingPageShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: pageTopCorner,
            bottomLeadingRadius: pagePose.corner,
            bottomTrailingRadius: pagePose.corner,
            topTrailingRadius: pageTopCorner,
            style: .continuous
        )
    }

    /// The same shadow the card has, there from the moment the page leaves
    /// the screen's edges. Sized up by what the page's scale will take off.
    @ViewBuilder
    private var floatingPageShadow: some View {
        if pageFloats {
            // In the page's own color: a new page has nothing painted yet.
            // Its corners stay put while the page's top ones round on the
            // way, so the blur is drawn once and only moves with the page;
            // under a 20-point blur the difference does not show.
            RoundedRectangle(cornerRadius: pagePose.corner, style: .continuous)
                .fill(sheetBackground)
                .shadow(color: .black.opacity(0.26), radius: 20, x: -4.4, y: 0)
                .frame(height: visiblePageHeight)
                .opacity(Double(overviewReveal))
        }
    }

    /// How far the page brings its color up into the status bar. A card is
    /// the page alone: once the page flies, the strip stays where it is, in
    /// the color behind everything, and the deck's backdrop covers it.
    private var pageStrip: CGFloat {
        pageFloats ? 0 : pageFrame.minY
    }

    /// The flying page's top corners: square while it still meets the
    /// strip, its card's own curve once it has shrunk into the card. Read
    /// from the page's own scale, so it follows every flight.
    private var pageTopCorner: CGFloat {
        guard pageFloats, let card = cardPose(), card.scale < 1 else { return 0 }
        let share = (1 - pagePose.scale) / (1 - card.scale)
        return pagePose.corner * min(1, max(0, share))
    }

    private var screenSize: CGSize {
        CGSize(width: pageFrame.width, height: pageFrame.maxY)
    }

    /// The reader, an error panel and the address editor own the page's
    /// gestures, so a pull there is not a reload. The find bar is handled by
    /// the web view itself.
    private var pullToRefreshAllowed: Bool {
        !addressEditing && model.readerArticle == nil && model.pageError == nil
    }

    /// The page stops at the bar: the plate is opaque, so there is nothing to
    /// paint under it and no viewport inset to reserve.
    /// What a new private page shows until something loads in it.
    private var incognitoNote: some View {
        VStack(spacing: 12) {
            Image("incognito")
                .resizable()
                .scaledToFit()
                .frame(width: 48, height: 38)
            Text("browser.incognito.note")
                .zenFont(19, weight: .semibold, design: .rounded)
        }
        .foregroundStyle(.secondary)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 160)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var webPane: some View {
        let neighbours = pages.neighbours
        return MiniBrowserRepresentable(
            model: model,
            bottomClearance: pageBottomClearance,
            pullToRefreshAllowed: pullToRefreshAllowed,
            previous: peeking ? neighbours.previous.map(peek) : nil,
            next: peeking ? neighbours.next.map(peek) : nil,
            slidingColor: peeking || pageFloats ? UIColor(sheetBackground) : nil,
            topOverflow: pageFrame.minY,
            currentTopOverflow: pageStrip,
            cornerRadius: revealingNewPage ? DisplayCorners.radius : pagePose.corner,
            topCornerRadius: pageTopCorner,
            clipsTop: pageFloats,
            visibleShare: pageFloats ? pagePose.visible : 1,
            fullscreen: fullscreenShown,
            // Sideways the page at rest runs from edge to edge: behind the
            // Dynamic Island, or (Settings › Appearance) clear of it, with
            // the strips beside it in the page's own background, as in
            // Safari. Not while it flies to a card, which is the page alone.
            reachesSides: sideways && !pageFloats && !showOverview && !revealingNewPage && !model.videoFullscreen,
            behindIsland: pageBehindIsland,
            sideColor: model.sideColor,
            onEdgeSwipe: { if fullscreenShown { exitButtonReveals += 1 } },
            onLeftEdgeSwipe: { if fullscreenShown { recordButtonReveals += 1 } }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Height the page has to keep clear at the bottom. Exactly the floating
    /// chrome while it is up, zero once it tucks away, computed from the same
    /// metrics the chrome draws with. The page stays full-bleed behind the
    /// glass; only its layout viewport ends above the bar, so cookie banners
    /// and sticky CTAs lay out in the visible strip instead of under it.
    private var pageBottomClearance: CGFloat {
        // Nothing to keep clear of while the chrome is away (the find bar's
        // turn included) or while the keyboard covers the bottom bar.
        // Leaving obscuredContentInsets non-zero under an open keyboard
        // adds a dead gap above the keys and shifts WebKit's caret, touch
        // targets, and top-layer popovers by that inset.
        guard !chromeHidden, keyboardOverlap == 0 else { return 0 }
        return MiniBrowserChromeMetrics.height(above: chromeBottomInset)
    }

    /// What waits past the last page: not a page yet, so it does not pretend to
    /// be one. A blank sheet grows up out of the background as the finger
    /// pulls it in, the way Safari's does.
    private var newPagePeek: some View {
        NewPagePeek(
            swipe: swipe,
            span: paneWidth + PageHostView.pageGap,
            paneWidth: paneWidth,
            background: Palette.background(scheme),
            sheet: defaultBackground
        )
    }

    private func peek(_ page: OpenPage) -> PeekingPage {
        PeekingPage(webView: page.model.webView, shot: page.shot, color: UIColor(pageColor(of: page.model)))
    }

    private static func windowSafeBottom() -> CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .safeAreaInsets.bottom ?? 0
    }

    private static func keyboardOverlap(from note: Notification) -> CGFloat {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return 0
        }
        let screenHeight = (note.object as? UIScreen)?.bounds.height
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?
                .bounds.height
            ?? 0
        guard screenHeight > 0 else { return 0 }
        return max(0, screenHeight - frame.minY)
    }

    private static func keyboardAnimation(from note: Notification) -> Animation {
        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let raw = note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
            ?? UIView.AnimationCurve.easeInOut.rawValue
        switch UIView.AnimationCurve(rawValue: raw) {
        case .linear:
            return .linear(duration: duration)
        case .easeIn:
            return .easeIn(duration: duration)
        case .easeOut:
            return .easeOut(duration: duration)
        default:
            return .easeInOut(duration: duration)
        }
    }

}

private extension MiniBrowserView {
    // MARK: Private section

    /// The lock cover is up: the private section with the lock on, while it
    /// is locked or the app is not in front (the app switcher's picture).
    /// Right after Face ID succeeds the app is still "not in front" while the
    /// system sheet goes; the cover leaves at once anyway.
    var privateSectionCovered: Bool {
        pages.showsPrivate && privateTabs.lockEnabled
            && (!privateTabs.isUnlocked || (scenePhase != .active && !privateTabs.justUnlocked))
    }

    /// Back in front with the private section locked: Face ID asks once by
    /// itself. After a cancel, the cover's Unlock button asks again.
    func askToUnlockIfNeeded() {
        guard scenePhase == .active, pages.showsPrivate, privateTabs.lockEnabled,
              !privateTabs.isUnlocked, !privateTabs.askedSinceLocked else { return }
        privateTabs.askedSinceLocked = true
        Task { _ = await privateTabs.unlock() }
    }

    /// The Private | Tabs switch. Opening the private section with the lock
    /// on asks for Face ID or the passcode first, every time.
    func switchSection(toPrivate: Bool) {
        guard toPrivate != pages.showsPrivate else { return }
        guard toPrivate else {
            privateTabs.lock()
            applySectionSwitch(toPrivate: false)
            return
        }
        Task { @MainActor in
            guard await privateTabs.unlock() else { return }
            applySectionSwitch(toPrivate: true)
        }
    }

    func applySectionSwitch(toPrivate: Bool) {
        if isAddressFocused { isAddressFocused = false }
        editingAddress = false
        startsInSearch = false
        pages.showSection(private: toPrivate)
        // A fresh grid, with the other section's cards, showing its newest.
        deckGeneration += 1
        scrollGridToActivePage()
        if !showOverview {
            showOverview = true
            overviewControls = true
            overviewReveal = 1
        }
    }

    /// Steps aside for the sidebar. Every page stays open (`OpenPagesStore.suspend`);
    /// the picture for the list is taken before the page leaves the screen.
    private func leaveBrowser() {
        guard !leaving else { return }
        leaving = true
        Task { @MainActor in
            if let page = pages.active { await pages.capture(page) }
            // The session ends once the cover is gone: while it slides away
            // it keeps showing the page, not an empty browser.
            onDismiss()
        }
    }

    /// Another page came on screen: the chrome starts over for it, in one
    /// step. A new page goes straight into the address field, the same way a
    /// tap on the bar does: the bar opens up while the keyboard comes.
    private func activePageChanged() {
        if isAddressFocused { isAddressFocused = false }
        keyboardOverlap = 0
        guard model.opensWithSearch else {
            holdChromeAnimation()
            editingAddress = false
            startsInSearch = false
            model.restoreAddressDisplay()
            return
        }
        guard !holdsNewPageSearch else { return }
        startNewPageSearch()
    }

    private func startNewPageSearch() {
        startsInSearch = true
        editingAddress = true
        DispatchQueue.main.async { isAddressFocused = true }
    }

    /// The chrome's springs belong to the user editing the address, not to a
    /// page change: they would run the bar through a morph mid-switch.
    private func holdChromeAnimation() {
        animateAddressChrome = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            animateAddressChrome = true
        }
    }

    /// How far up the finger has to go for the page to reach its card's size.
    private var pullTravel: CGFloat { max(screenSize.height * 0.32, 1) }

    /// The page's place in the deck: the front, unless it was just swiped to.
    private var activeDeckIndex: Int {
        let ordered = pages.deckOrder
        return ordered.firstIndex { $0.id == pages.activeID } ?? max(0, ordered.count - 1)
    }

    /// Where the page has to be to lie exactly on its card.
    private func cardPose() -> PageCardPose? {
        guard screenSize.width > 0, screenSize.height > 0, pages.active?.essentialID == nil else { return nil }
        return pose(for: gridGeometry().frame(index: activeDeckIndex, scroll: gridScroll.offset))
    }

    /// The finger took hold of the page: the deck goes in behind it right
    /// away, and the page's picture is taken while it is still the whole page.
    private func beginPagePull() {
        guard let page = pages.active, !committingPull else { return }
        transitionEpoch += 1
        // A flight cut short must not hold back the search of later new pages.
        holdsNewPageSearch = false
        aheadReveal = activeDeckIndex < pages.pages.count - 1 ? 0 : 1
        pullPassedPoint = false
        // A card may still be growing into this page, and that deck has its
        // focus and order from before. A page coming back keeps its deck.
        if !pageFloats {
            deckGeneration += 1
            // The grid shows this page's card, so the page has a card to land on.
            scrollGridToActivePage()
        }
        expandingCardID = nil
        cardExpansion = 0
        overviewHoldsCards = false
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { model.collapseMenu() }
        hiddenCardID = page.id
        // Round from the first point on: the display's own curve, so nothing
        // changes where the page meets the screen's edge.
        if let card = cardPose() { pagePose.corner = card.corner }
        pageFloats = true
        // A card's cover cut short on its way out is this flight's now.
        privateCoverHolds = false
        if model.isPrivate {
            withAnimation(.easeOut(duration: 0.22)) { privateCoverFade = 1 }
        }
        showOverview = true
        // The overview's controls are there from the first point on, where
        // they will stay: the deck's buttons, not part of the page in flight.
        withAnimation(.easeOut(duration: 0.18)) { overviewControls = true }
        Task { @MainActor in
            await pages.capture(page)
        }
    }

    /// The page shrinks under the finger, like an app pulled up from the home
    /// bar: bottom edge with the finger, the deck coming in around it.
    private func updatePagePull(_ translation: CGSize) {
        guard pageFloats, !committingPull, let card = cardPose() else { return }
        let progress = min(1, max(0, -translation.height / pullTravel))
        let eased = 1 - pow(1 - progress, 1.7)
        pagePose = PageCardPose(
            x: translation.width * 0.6,
            y: min(0, translation.height),
            scale: 1 - (1 - card.scale) * eased,
            corner: card.corner,
            visible: 1 - (1 - card.visible) * eased
        )
        let appearing = min(1, max(0, (progress - 0.03) / 0.52))
        overviewReveal = appearing * appearing * (3 - 2 * appearing)
        let passed = progress > Self.pullCommitPoint
        if passed != pullPassedPoint {
            pullPassedPoint = passed
            if passed { AppServices.haptics.selectionChanged() }
        }
    }

    private static let pullCommitPoint: CGFloat = 0.16

    /// A pull past the point, or a throw upwards, goes on to the deck. A pull
    /// back down, or too short a one, gives the page back.
    private func endPagePull(_ end: PagePullEnd) {
        guard pageFloats, !committingPull else { return }
        let progress = -end.translation.height / pullTravel
        let opens = !end.cancelled && end.velocity < 250
            && (progress > Self.pullCommitPoint || end.velocity < -350)
        if opens {
            landOnCard(velocity: end.velocity)
        } else {
            returnPage()
        }
    }

    /// The page lands on its card at the finger's speed. The card takes over
    /// once it is there, and the dock changes its controls while the page flies.
    private func landOnCard(velocity: CGFloat) {
        guard let card = cardPose() else {
            settleFloatingPage()
            fadeOverviewIn()
            return
        }
        transitionEpoch += 1
        let epoch = transitionEpoch
        committingPull = true
        let distance = card.y - pagePose.y
        let speed = distance == 0 ? 0 : min(10, max(-10, velocity / distance))
        withAnimation(.interpolatingSpring(duration: 0.42, bounce: 0, initialVelocity: speed)) {
            pagePose = card
            overviewReveal = 1
        } completion: {
            guard epoch == transitionEpoch else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                hiddenCardID = nil
                pageFloats = false
                pagePose = .identity
                committingPull = false
            }
            withAnimation(.spring(duration: 0.32, bounce: 0)) { aheadReveal = 1 }
        }
        // The controls are already the overview's (see `beginPagePull`).
        overviewControls = true
    }

    /// The page at once where a landing would leave it, under its card.
    private func settleFloatingPage() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            hiddenCardID = nil
            pageFloats = false
            pagePose = .identity
            committingPull = false
            chromeFade = 1
            overviewReveal = 1
            aheadReveal = 1
        }
    }

    private func returnPage() {
        transitionEpoch += 1
        let epoch = transitionEpoch
        committingPull = false
        withAnimation(.easeOut(duration: 0.18)) { overviewControls = false }
        withAnimation(.spring(duration: 0.36, bounce: 0)) {
            pagePose = PageCardPose(x: 0, y: 0, scale: 1, corner: pagePose.corner)
            overviewReveal = 0
            chromeFade = 1
            privateCoverFade = 0
        } completion: {
            guard epoch == transitionEpoch else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                pagePose = .identity
                showOverview = false
                pageFloats = false
                hiddenCardID = nil
                aheadReveal = 1
            }
        }
    }

    /// The dock's button takes the same way the finger does.
    /// An Essentials tile: its page comes up (opened at the saved address if
    /// it had none). It has no card to grow from, so the deck fades away.
    private func openEssential(_ item: BrowserEssential) {
        guard expandingCardID == nil else { return }
        if pageFloats { settleFloatingPage() }
        pages.openEssential(item)
        fadeOverviewOut()
    }

    private func openOverview() {
        guard !reduceMotion, pages.active != nil, pages.active?.essentialID == nil else {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { model.collapseMenu() }
            fadeOverviewIn()
            return
        }
        beginPagePull()
        let epoch = transitionEpoch
        Task { @MainActor in
            // The deck has to be on screen for its way in to animate.
            try? await Task.sleep(for: .milliseconds(30))
            guard epoch == transitionEpoch, pageFloats else { return }
            landOnCard(velocity: 0)
        }
    }

    private func fadeOverviewIn() {
        // A fade-out still running must not hide the deck coming back.
        transitionEpoch += 1
        overviewHoldsCards = false
        holdsNewPageSearch = false
        if !showOverview { scrollGridToActivePage() }
        showOverview = true
        overviewControls = true
        // With no flight, a private page is covered as the deck fades in
        // over it, so the site never shows through.
        if model.isPrivate { privateCoverHolds = true }
        withAnimation(.easeOut(duration: 0.2)) {
            overviewReveal = 1
            if model.isPrivate { privateCoverFade = 1 }
        }
    }

    private func fadeOverviewOut() {
        transitionEpoch += 1
        let epoch = transitionEpoch
        overviewControls = false
        // The page coming back: covered under the deck, uncovered with it.
        if model.isPrivate {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                privateCoverHolds = true
                privateCoverFade = 1
            }
        }
        withAnimation(.easeOut(duration: 0.2)) {
            overviewReveal = 0
            privateCoverFade = 0
        } completion: {
            guard epoch == transitionEpoch else { return }
            showOverview = false
            privateCoverHolds = false
        }
    }

    /// The tapped card grows to the whole screen inside the deck, so the
    /// cards lying on it run off over it instead of it jumping in front of them.
    /// The live page takes over under the finished card.
    private func closeOverview(to page: OpenPage) {
        guard expandingCardID == nil else { return }
        if pageFloats {
            // Tapped while the page was still landing.
            if page.id == pages.activeID {
                returnPage()
                return
            }
            settleFloatingPage()
        }
        let wasAsleep = page.model.webView == nil
        // Chosen here, it is the current page at once. The deck's order still
        // holds for a moment, so going straight back to the deck — or swiping
        // from the page — finds the tab where it was, not already at the front.
        pages.beginSwitching()
        pages.activate(page.id)
        pages.finishSwitching(after: .seconds(1.5))
        guard !reduceMotion else {
            fadeOverviewOut()
            return
        }
        transitionEpoch += 1
        let epoch = transitionEpoch
        overviewControls = false
        if page.model.isPrivate {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                privateCoverHolds = true
                privateCoverFade = 1
            }
        }
        withAnimation(PageGridGeometry.openMotion) {
            expandingCardID = page.id
            cardExpansion = 1
            overviewReveal = 0
        } completion: {
            guard epoch == transitionEpoch else { return }
            Task { @MainActor in
                if wasAsleep { await waitForFirstPaint(of: page) }
                guard epoch == transitionEpoch else { return }
                // A cut, not a fade: the card shows this very page, and the
                // two blended into each other dimmed for a few frames.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    showOverview = false
                    expandingCardID = nil
                    cardExpansion = 0
                }
                // The card's cover is the page's now, and fades into the site.
                if privateCoverHolds { releasePrivateCover() }
            }
        }
    }

    private func releasePrivateCover() {
        withAnimation(.easeOut(duration: 0.28)) { privateCoverFade = 0 } completion: {
            guard privateCoverFade == 0 else { return }
            privateCoverHolds = false
        }
    }

    /// The browser's own history, opened from the overview's dock.
    // MARK: - Keyboard shortcuts

    /// Buttons nobody sees: each carries a shortcut, and its title is what
    /// the ⌘ list shows.
    private var keyCommands: some View {
        Group {
            Button(String(localized: "New Tab")) { openNewPage() }
                .keyboardShortcut("t", modifiers: .command)
            Button(String(localized: "Close Tab")) { closeActiveTab() }
                .keyboardShortcut("w", modifiers: .command)
            Button(String(localized: "Open Location")) { focusAddress() }
                .keyboardShortcut("l", modifiers: .command)
            Button(String(localized: "Reload")) { onPage { $0.reload() } }
                .keyboardShortcut("r", modifiers: .command)
            Button(String(localized: "Stop Loading")) { onPage { $0.stopLoading() } }
                .keyboardShortcut(".", modifiers: .command)
            Button(String(localized: "Back")) { onPage { $0.goBack() } }
                .keyboardShortcut("[", modifiers: .command)
            Button(String(localized: "Forward")) { onPage { $0.goForward() } }
                .keyboardShortcut("]", modifiers: .command)
            Button(String(localized: "Show Next Tab")) { stepTab(forward: true) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button(String(localized: "Show Previous Tab")) { stepTab(forward: false) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button(String(localized: "Show All Tabs")) { toggleOverview() }
                .keyboardShortcut("\\", modifiers: [.command, .shift])
            Button(String(localized: "Find on Page")) { onPage { $0.presentFindOnPage() } }
                .keyboardShortcut("f", modifiers: .command)
            Button(String(localized: "Reader")) { onPage { $0.toggleReader() } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button(String(localized: "Zoom In")) { onPage { $0.zoomIn() } }
                .keyboardShortcut("+", modifiers: .command)
            Button(String(localized: "Zoom Out")) { onPage { $0.zoomOut() } }
                .keyboardShortcut("-", modifiers: .command)
            Button(String(localized: "Actual Size")) { onPage { $0.resetPageZoom() } }
                .keyboardShortcut("0", modifiers: .command)
            Button(String(localized: "History")) { openHistory() }
                .keyboardShortcut("y", modifiers: .command)
            Button(String(localized: "Downloads")) { showDownloads = true }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button(String(localized: "Fullscreen")) { onPage { _ in fullscreen.toggle() } }
                .keyboardShortcut("f", modifiers: [.command, .control])
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? String(localized: "Show Last Tab") : String(localized: "Show Tab \(number)")) {
                    showTab(number: number)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A page action, only while a page is on screen (not the overview).
    private func onPage(_ action: (MiniBrowserModel) -> Void) {
        guard !showOverview, let page = pages.active else { return }
        action(page.model)
    }

    private func closeActiveTab() {
        guard !showOverview, let page = pages.active else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0)) { _ = pages.close(page.id) }
    }

    private func focusAddress() {
        guard !showOverview, pages.active != nil else { return }
        if fullscreen { fullscreen = false }
        beginAddressEditing()
    }

    /// ⌃Tab and ⌃⇧Tab: the neighbour in the address bar's swipe order.
    private func stepTab(forward: Bool) {
        guard !showOverview else { return }
        let neighbours = pages.neighbours
        guard let target = forward ? neighbours.next : neighbours.previous else { return }
        pages.activate(target.id)
    }

    /// ⌘1 to ⌘8 open that tab; ⌘9 the last one, as in Safari.
    private func showTab(number: Int) {
        let list = pages.pages
        guard !list.isEmpty else { return }
        let page = number == 9 ? list[list.count - 1] : (number <= list.count ? list[number - 1] : nil)
        guard let page else { return }
        if showOverview {
            closeOverview(to: page)
        } else {
            pages.activate(page.id)
        }
    }

    private func toggleOverview() {
        if showOverview {
            if let page = pages.active ?? pages.recencyOrder.last { closeOverview(to: page) }
        } else if pages.active != nil {
            openOverview()
        }
    }

    private func openHistory() {
        historyShown = true
    }

    /// A page from the browser's history. It lands in the page on screen, the
    /// way a typed address would; with the overview opened from home there is
    /// no page yet, so a new one takes it.
    private func openVisit(_ visit: BrowserVisit) {
        guard let url = URL(string: visit.url) else { return }
        let page: OpenPage
        if let active = pages.active {
            active.model.loadVisit(visit)
            page = active
        } else {
            page = pages.open(url: url)
        }
        guard showOverview else { return }
        // The sheet has already closed; the deck goes with it.
        closeOverview(to: page)
    }

    /// A page that was asleep has an empty web view at first, and fading the
    /// card away would flash it. The card stays over it until the page has
    /// loaded. It lets touches through meanwhile, so waiting blocks nothing.
    private func waitForFirstPaint(of page: OpenPage) async {
        var sawLoading = false
        for _ in 0..<80 {
            let model = page.model
            if model.isLoading { sawLoading = true }
            if model.estimatedProgress >= 0.9 || (sawLoading && !model.isLoading) { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Where a new page starts, on screen. From the overview: the + itself,
    /// so the page grows out of the button the moment it is pressed.
    /// Otherwise (a shortcut from a page): where its card would go in the
    /// grid, after the last one (asked before the page is made, so the deck
    /// counts it already).
    private func newPageStartRect() -> CGRect? {
        guard screenSize.width > 0, screenSize.height > 0 else { return nil }
        if overviewControls, !newPageButtonFrame.isEmpty {
            return newPageButtonFrame
        }
        let count = pages.pages.count + 1
        return gridGeometry(count: count).frame(index: count - 1, scroll: gridScroll.offset)
    }

    /// A blank sheet comes in from the right and grows to the whole screen.
    /// The deck stays exactly where it is: only the new page moves, and the
    /// cards are covered instead of sliding or fading away under it.
    /// A new page for `url` (a bookmark), or a blank one for a search.
    private func openNewPage(url: URL? = nil) {
        // A second + while the first page is still on its way: that one is made now.
        openPendingNewPage()
        transitionEpoch += 1
        let epoch = transitionEpoch
        // A cover held for the page the deck faded in over is not the new page's.
        privateCoverHolds = false
        pages.releaseSwitchingOrder()
        // The deck stays as it was while it goes: no card joins it on the way out.
        overviewHoldsCards = true
        guard !reduceMotion, let start = newPageStartRect() else {
            // No flight follows: the page change starts the search as usual.
            pages.open(url: url)
            overviewControls = false
            withAnimation(.easeOut(duration: 0.2)) { overviewReveal = 0 } completion: {
                guard epoch == transitionEpoch else { return }
                showOverview = false
                overviewHoldsCards = false
            }
            return
        }
        // Only a blank surface flies, in a layer of its own: the page host
        // stays where it is. Lifting the page host over the deck, and making
        // the page's web view, both held the main thread, which kept a grey
        // card sitting on the + before anything moved. The page is made
        // once the surface covers the screen.
        holdsNewPageSearch = true
        pendingNewPage = PendingNewPage(epoch: epoch, url: url)
        newPageFlightStart = start
        // Inserted inside the animation: the surface's transition grows it
        // from the + in this same frame, with no step in between.
        withAnimation(.spring(duration: 0.38, bounce: 0)) {
            newPageFlying = true
        } completion: {
            guard epoch == transitionEpoch else { return }
            // The search starts with the page change, as for any new page
            // (and a bookmark's page just loads). Only now: bringing up the
            // keyboard holds the main thread too.
            holdsNewPageSearch = false
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                openPendingNewPage()
                newPageFlying = false
                // The surface covers the deck by now; it goes without a trace.
                showOverview = false
                overviewHoldsCards = false
                overviewReveal = 0
                overviewControls = false
            }
            withAnimation(.easeOut(duration: 0.22)) { chromeFade = 1 }
        }
        withAnimation(.easeOut(duration: 0.1)) { chromeFade = 0 }
    }

    /// The new page's surface on its way from the + to the whole screen.
    private var newPageFlightLayer: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let start = newPageFlightStart.offsetBy(dx: -origin.x, dy: -origin.y)
            let end = CGRect(origin: .zero, size: proxy.size)
            if newPageFlying {
                ZStack {
                    defaultBackground
                    Palette.lift(scheme)
                }
                .transition(.modifier(
                    active: NewPageFlightFrame(rect: start, corner: min(start.width, start.height) / 2),
                    identity: NewPageFlightFrame(rect: end, corner: DisplayCorners.radius)
                ))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// Makes the new page still waiting for its flight to land, if there is one.
    private func openPendingNewPage() {
        guard let pending = pendingNewPage else { return }
        pendingNewPage = nil
        pages.open(url: pending.url)
    }

    /// A swipe started: the neighbours wake and take their places beside the page.
    private func beginSwipe() {
        pages.beginSwitching()
        pages.prepareNeighbours()
        peeking = true
        Task { await pictureActivePage() }
    }

    private func pictureActivePage() async {
        guard let page = pages.active else { return }
        await pages.capture(page)
    }

    /// Back on a page a link opened, once it has no history left: it ends, and
    /// the page that opened it comes back.
    private func returnToOpener() {
        guard let page = pages.active else { return }
        pages.close(page.id)
    }

    /// The finger let go. The spring takes over at the finger's own speed, so
    /// the page never changes pace. Pages already sit where they end up, so
    /// the switch itself shows nothing.
    private func finishSwipe(_ end: PageSwipeEnd) {
        pages.finishSwitching()
        let span = paneWidth + PageHostView.pageGap
        guard end.target != .stay else {
            let speed = pageSwipe == 0 ? 0 : -end.velocity / pageSwipe
            withAnimation(.interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: speed)) {
                pageSwipe = 0
            } completion: {
                guard pageSwipe == 0 else { return }
                peeking = false
                revealingNewPage = false
            }
            return
        }
        let destination = end.direction * span
        let distance = destination - pageSwipe
        let speed = distance == 0 ? 0 : end.velocity / distance
        withAnimation(
            .interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: speed),
            completionCriteria: .logicallyComplete
        ) {
            pageSwipe = destination
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                switch end.target {
                case .page(let id): pages.activate(id)
                case .newPage: pages.open(url: nil)
                case .stay: break
                }
                peeking = false
                revealingNewPage = false
                pageSwipe = 0
            }
        }
        AppServices.haptics.selectionChanged()
    }

    private func beginAddressEditing() {
        // The full URL is written while the collapsed bar is still a label.
        // The text field is created afterwards, already holding that string.
        model.prepareAddressForEditing()
        model.collapseMenu()
        editingAddress = true
    }

    private func cancelAddressEditing() {
        if model.pageURL != nil {
            if isAddressFocused {
                isAddressFocused = false
            } else {
                editingAddress = false
                startsInSearch = false
                model.restoreAddressDisplay()
            }
        } else if let page = pages.active {
            // A new page nothing was typed into: it ends, and the page before
            // it comes back. The last one stays, as a blank page with the
            // keyboard down: the browser is the main screen.
            if let previous = pages.neighbours.previous {
                slideBack(from: page, to: previous)
            } else if pages.pages.count > 1 {
                pages.close(page.id)
            } else if isAddressFocused {
                isAddressFocused = false
            } else {
                editingAddress = false
                startsInSearch = false
            }
        }
    }

    /// The way back from a new page runs the way it came: the keyboard goes
    /// down while the page before slides in from the side, live.
    private func slideBack(from page: OpenPage, to previous: OpenPage) {
        pages.prepareNeighbours()
        peeking = true
        // Resign first: the field goes once it has let go, so the keyboard
        // leaves with the page instead of waiting for it.
        if isAddressFocused {
            isAddressFocused = false
        } else {
            editingAddress = false
            startsInSearch = false
        }
        withAnimation(
            .spring(duration: 0.34, bounce: 0),
            completionCriteria: .logicallyComplete
        ) {
            pageSwipe = paneWidth + PageHostView.pageGap
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                // The page that slid in stays; closing alone would pick by list.
                pages.activate(previous.id)
                pages.close(page.id)
                peeking = false
                pageSwipe = 0
            }
        }
    }

    private func errorPanel(_ error: BrowserPageError) -> some View {
        BrowserErrorPanel(
            error: error,
            host: model.failedURL.map(BrowserInput.displayText(for:)) ?? "",
            isLoading: model.isLoading,
            onRetry: { model.retryFailedLoad() },
            onSearch: { model.searchFailedHost() },
            onOpenExternally: { model.openCurrentInExternalBrowser() },
            onLeave: {
                guard model.leaveErrorPage(), let page = pages.active else { return }
                // Closing the last page leaves a blank one (`activeID` handler).
                pages.close(page.id)
            }
        )
    }

    private func submitAddress() {
        // Resolve first. Closing the field clears the "just submitted" latch,
        // and a text change in between must not start a suggest request.
        model.submitAddress()
        endAddressEditing()
    }

    private func pickSuggestion(_ suggestion: String) {
        model.selectSuggestion(suggestion)
        endAddressEditing()
    }

    private func pickVisit(_ visit: BrowserVisit) {
        model.openVisit(visit)
        endAddressEditing()
    }

    private func endAddressEditing() {
        if isAddressFocused {
            isAddressFocused = false
        } else {
            editingAddress = false
            startsInSearch = false
        }
    }

    // MARK: - Pin Refusal Toast

    private func noticeButton(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .zenFont(15, weight: prominent ? .bold : .semibold, design: .rounded)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(prominent ? 0.12 : 0.06), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func pinNoticeToast(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: model.pinNoticeSymbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)

            Text(text)
                .zenFont(16, weight: .semibold, design: .rounded)
                .foregroundStyle(.primary)
                // Most notices take a line or two; a long one keeps all of it.
                .lineLimit(5)

            if let action = model.noticeActionTitle {
                Spacer(minLength: 4)
                if let second = model.noticeSecondTitle {
                    noticeButton(second, prominent: false) { model.runNoticeAction(second: true) }
                }
                noticeButton(action, prominent: true) { model.runNoticeAction() }
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .liquidGlassCapsule(interactive: true)
        .floatingGlassShadow(scheme: scheme)
        .transition(.asymmetric(
            insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.95)),
            removal: .move(edge: .bottom).combined(with: .opacity)
        ))
    }

}

/// The live page between full screen and its card. Scaled about the bottom
/// edge, the one that travels with the finger.
struct PageCardPose: Equatable {
    var x: CGFloat
    var y: CGFloat
    var scale: CGFloat
    var corner: CGFloat
    /// The share of the page's height that shows, from its top: 1 for the
    /// whole page, less on a card shorter than the page (the top of the page,
    /// as in Safari).
    var visible: CGFloat = 1

    static let identity = PageCardPose(x: 0, y: 0, scale: 1, corner: 0)
}

// MARK: - Reading view

/// The page as plain text. Covers the web pane and stops clear of the bar, so
/// the browser controls stay where they are while reading.
private struct ReaderView: View {
    let article: ReaderArticle
    let scheme: ColorScheme
    /// Height of the floating chrome the text must stay above.
    var bottomClearance: CGFloat = 0
    var onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                topBar

                if !article.title.isEmpty {
                    Text(article.title)
                        .zenFont(26, weight: .bold, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !article.byline.isEmpty {
                    Text(article.byline)
                        .zenFont(13, weight: .medium, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                }

                ForEach(blocks) { block in
                    blockView(block)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 36 + bottomClearance)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background(scheme))
        .accessibilityLabel(Text("browser.reader"))
    }

    /// The extracted body. A leading heading that just repeats the title is
    /// dropped so the title is not printed twice.
    private var blocks: [ReaderBlock] {
        var items = article.blocks
        while let first = items.first, first.kind == "h1" || first.kind == "h2" {
            guard first.text.caseInsensitiveCompare(article.title) == .orderedSame else { break }
            items.removeFirst()
        }
        return items
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text(article.site.isEmpty ? article.title : article.site)
                .zenFont(12, weight: .semibold, design: .rounded)
                .tracking(0.6)
                .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                .lineLimit(1)

            Spacer(minLength: 8)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                    .frame(width: 32, height: 32)
                    .background(Palette.lift(scheme), in: Circle())
                    .glassRim(cornerRadius: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(SquircleButtonStyle())
            .accessibilityLabel(Text("common.done"))
        }
    }

    @ViewBuilder
    private func blockView(_ block: ReaderBlock) -> some View {
        switch block.kind {
        case "h1", "h2":
            Text(block.text)
                .zenFont(20, weight: .semibold, design: .rounded)
                .foregroundStyle(Palette.ink(scheme))
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
        case "h3", "h4", "h5", "h6":
            Text(block.text)
                .zenFont(17, weight: .semibold, design: .rounded)
                .foregroundStyle(Palette.ink(scheme))
                .padding(.top, 4)
                .fixedSize(horizontal: false, vertical: true)
        case "blockquote":
            Text(block.text)
                .zenFont(16, design: .rounded)
                .italic()
                .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Palette.ink(scheme).opacity(0.25))
                        .frame(width: 2)
                }
                .fixedSize(horizontal: false, vertical: true)
        case "pre":
            Text(block.text)
                .zenFont(13.5, design: .monospaced)
                .foregroundStyle(Palette.ink(scheme).opacity(0.85))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Palette.lift(scheme),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        case "li":
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(verbatim: "•")
                    .zenFont(15, weight: .bold, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                Text(block.text)
                    .zenFont(17, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
        default:
            Text(block.text)
                .zenFont(17, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.9))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The browser's own history, over whatever is on screen: a page or the
/// overview. A modifier of its own so the browser's body stays one expression
/// the type checker can still read.
private struct BrowserHistoryPresenter: ViewModifier {
    @Binding var isPresented: Bool
    var onOpen: (BrowserVisit) -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            BrowserHistoryView(onOpen: onOpen)
                .presentationDragIndicator(.visible)
        }
    }
}

/// The swipe between pages, shared by the views that move with it.
@MainActor
@Observable
final class PageSwipeOffset {
    var x: CGFloat = 0
}

/// Moves the page with the swipe. Its own view, so a frame of the finger
/// redraws this and not the browser around it.
private struct PageSwipeShift: ViewModifier {
    let swipe: PageSwipeOffset

    func body(content: Content) -> some View {
        content.offset(x: swipe.x)
    }
}

/// Tells the browser how far the swipe is, from a view of its own.
private struct PageSwipeWatch: ViewModifier {
    let swipe: PageSwipeOffset
    let action: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: swipe.x) { _, offset in action(offset) }
    }
}

/// What waits past the last page: not a page yet, so it does not pretend to
/// be one. A blank sheet grows up out of the background as the finger pulls
/// it in, the way Safari's does.
private struct NewPagePeek: View {
    let swipe: PageSwipeOffset
    let span: CGFloat
    let paneWidth: CGFloat
    let background: Color
    let sheet: Color

    var body: some View {
        let progress = span > 0 ? min(1, max(0, -swipe.x / span)) : 0
        ZStack {
            background
                .ignoresSafeArea()
            RoundedRectangle(cornerRadius: DisplayCorners.radius, style: .continuous)
                .fill(sheet)
                .ignoresSafeArea()
                .scaleEffect(0.9 + 0.1 * progress)
                .offset(x: (1 - progress) * paneWidth * 0.3)
                .opacity(0.45 + 0.55 * progress)
        }
        .allowsHitTesting(false)
    }
}

/// The way out of fullscreen. It shows for two seconds, then slides off to
/// the right, so no corner of the page stays covered; a swipe in from the
/// right edge (top half) slides it back for a few seconds.
private struct FullscreenExitButton: View {
    /// Bumped by each edge swipe.
    let reveals: Int
    let action: () -> Void
    @State private var shown = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .floatingGlassCapsule()
        }
        .buttonStyle(.plain)
        // Sideways, the edge's safe area is wider than the button's travel:
        // it fades out as well, so no half of it stays behind.
        .offset(x: shown ? 0 : 90)
        .opacity(shown ? 1 : 0)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: shown)
        .allowsHitTesting(shown)
        .accessibilityLabel(Text("Exit fullscreen"))
        .onAppear { hide(after: 2) }
        .onChange(of: reveals) { _, _ in
            shown = true
            hide(after: 3)
        }
        .onDisappear { hideTask?.cancel() }
    }

    private func hide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            shown = false
        }
    }
}

/// Fullscreen's record button, on the left edge: hidden until a swipe in
/// from that edge, then there for a few seconds. While recording it is the
/// red stop button with the time.
private struct FullscreenRecordButton: View {
    /// Bumped by each edge swipe.
    let reveals: Int
    let action: () -> Void
    /// The app-wide recorder; reading it is enough for the view to follow it.
    private let recording = ScreenRecording.shared
    @State private var shown = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        Button {
            action()
            hide(after: 1.5)
        } label: {
            if recording.isRecording, let startedAt = recording.startedAt {
                HStack(spacing: 6) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(startedAt, style: .timer)
                        .zenFont(14, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .frame(width: 92, height: 44)
                .background(Color.red, in: Capsule())
                .contentShape(Capsule())
            } else {
                Image(systemName: "record.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.red)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .floatingGlassCapsule()
            }
        }
        .buttonStyle(.plain)
        .offset(x: shown ? 0 : -110)
        .opacity(shown ? 1 : 0)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: shown)
        .allowsHitTesting(shown)
        .accessibilityLabel(recording.isRecording ? Text("Stop recording") : Text("Record screen"))
        .onChange(of: reveals) { _, _ in
            shown = true
            hide(after: 3)
        }
        .onDisappear { hideTask?.cancel() }
    }

    private func hide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            shown = false
        }
    }
}

/// The download capsule: a file arriving, waiting for its folder, or the
/// answer to either, in the same glass as the browser's other toasts. Its own
/// view, so progress redraws this and not the browser around it.
private struct DownloadCapsuleView: View {
    /// The browser's own scheme, for the shadow under the glass.
    let shadowScheme: ColorScheme
    let onOpenPanel: () -> Void
    @State private var downloads = BrowserDownloads.shared
    @State private var manager = DownloadManager.shared

    var body: some View {
        if let capsule = BrowserDownloadCapsule.content(for: downloads.capsuleTasks) {
            capsuleView(capsule)
        } else if let item = manager.capsuleItems.first {
            ManagerDownloadCapsule(
                item: item,
                others: manager.capsuleItems.count - 1,
                speed: manager.speeds[item.id] ?? 0,
                shadowScheme: shadowScheme,
                onOpenPanel: onOpenPanel
            )
        }
    }

    private func capsuleView(_ capsule: BrowserDownloadCapsule.Content) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(downloadTitle(capsule))
                        .zenFont(15, weight: .semibold, design: .rounded)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if capsule.kind == .fetching, let fraction = capsule.fraction {
                        Text(BrowserDownloadCapsule.percentLabel(fraction))
                            .zenFont(13, weight: .medium, design: .rounded)
                            .foregroundStyle(.primary.opacity(0.6))
                            .monospacedDigit()
                    }
                }

                switch capsule.kind {
                case .fetching:
                    downloadProgressBar(capsule.fraction)
                case .failed:
                    if let reason = capsule.reason {
                        Text(reason)
                            .zenFont(12, weight: .regular, design: .rounded)
                            .foregroundStyle(.primary.opacity(0.6))
                            .lineLimit(2)
                    }
                case .saved:
                    if let note = capsule.reason {
                        Text(note)
                            .zenFont(12, weight: .regular, design: .rounded)
                            .foregroundStyle(.primary.opacity(0.6))
                            .lineLimit(2)
                    }
                case .choosingFolder:
                    EmptyView()
                }
            }

            if capsule.kind == .fetching {
                Button {
                    BrowserDownloads.shared.cancel(taskIDs: capsule.taskIDs)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.primary.opacity(0.6))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(.primary.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("browser.download.cancel"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .contentShape(Capsule())
        // A tap anywhere but its cancel opens the Downloads panel.
        .onTapGesture(perform: onOpenPanel)
        .liquidGlassCapsule(interactive: true)
        .floatingGlassShadow(scheme: shadowScheme)
    }

    /// A thin bar that fills as the bytes arrive; a file whose size the server
    /// never named spins instead, because the bar would be a guess.
    @ViewBuilder
    private func downloadProgressBar(_ fraction: Double?) -> some View {
        if let fraction {
            GeometryReader { space in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.12))
                    Capsule()
                        .fill(.primary.opacity(0.75))
                        .frame(width: max(2, space.size.width * fraction))
                }
            }
            .frame(width: 148, height: 3)
        } else {
            ProgressView()
                .controlSize(.mini)
        }
    }

    private func downloadTitle(_ capsule: BrowserDownloadCapsule.Content) -> String {
        switch capsule.kind {
        case .fetching:
            return capsule.count == 1
                ? String(localized: "browser.download.started \(capsule.fileName)")
                : String(localized: "browser.download.started_many \(capsule.count)")
        case .choosingFolder:
            return capsule.count == 1
                ? String(localized: "browser.download.choose_folder \(capsule.fileName)")
                : String(localized: "browser.download.choose_folder_many \(capsule.count)")
        case .saved:
            return capsule.count == 1
                ? String(localized: "browser.download.finished \(capsule.fileName)")
                : String(localized: "browser.download.saved_many \(capsule.count)")
        case .failed:
            return capsule.count == 1
                ? String(localized: "browser.download.failed_name \(capsule.fileName)")
                : String(localized: "browser.download.failed_many \(capsule.count)")
        }
    }
}

/// The download manager's capsule: the first download running, with its
/// percentage and speed, a recording's length, or how it ended.
private struct ManagerDownloadCapsule: View {
    let item: DownloadItem
    /// How many more downloads are running behind this one.
    let others: Int
    let speed: Double
    let shadowScheme: ColorScheme
    let onOpenPanel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title)
                    .zenFont(15, weight: .semibold, design: .rounded)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.state == .running, item.kind != .live, let fraction = item.fraction {
                    GeometryReader { space in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.primary.opacity(0.12))
                            Capsule()
                                .fill(.primary.opacity(0.75))
                                .frame(width: max(2, space.size.width * fraction))
                        }
                    }
                    .frame(width: 148, height: 3)
                }
                if let line {
                    Text(verbatim: line)
                        .zenFont(12, weight: .regular, design: .rounded)
                        .foregroundStyle(item.state == .failed ? Color.red : .primary.opacity(0.6))
                        .monospacedDigit()
                        .lineLimit(2)
                }
            }

            if item.state == .running {
                Button {
                    if item.kind == .live {
                        DownloadManager.shared.stopRecording(item.id)
                    } else {
                        DownloadManager.shared.pause(item.id)
                    }
                } label: {
                    Image(systemName: item.kind == .live ? "stop.fill" : "pause.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(item.kind == .live ? Color.red : .primary.opacity(0.6))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(.primary.opacity(0.1)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.kind == .live ? Text("Stop and save") : Text("Pause"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .contentShape(Capsule())
        .onTapGesture(perform: onOpenPanel)
        .accessibilityAddTraits(.isButton)
        .liquidGlassCapsule(interactive: true)
        .floatingGlassShadow(scheme: shadowScheme)
    }

    private var title: String {
        switch item.state {
        case .saved: String(localized: "browser.download.finished \(item.fileName)")
        case .failed: String(localized: "browser.download.failed_name \(item.fileName)")
        default: others > 0 ? "\(item.fileName) +\(others)" : item.fileName
        }
    }

    private var line: String? {
        switch item.state {
        case .running where item.kind == .live:
            return [String(localized: "Recording \(item.note ?? "0:00")"), DownloadFormat.size(item.bytesReceived)]
                .joined(separator: " \u{00B7} ")
        case .running:
            return DownloadFormat.liveLine(item, speed: speed)
        case .finishing:
            return item.kind == .file ? String(localized: "Saving\u{2026}") : String(localized: "Putting the video together\u{2026}")
        case .saved:
            return item.kind == .file ? nil : item.note
        case .failed:
            return item.failure
        default:
            return nil
        }
    }
}

/// The new page's surface at one point of its flight: where it is on screen
/// and how round its corners are. Animatable, so the transition between the
/// + and the whole screen moves both together.
private struct NewPageFlightFrame: ViewModifier, Animatable {
    var rect: CGRect
    var corner: CGFloat

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGFloat> {
        get { AnimatablePair(rect.animatableData, corner) }
        set {
            rect.animatableData = newValue.first
            corner = newValue.second
        }
    }

    func body(content: Content) -> some View {
        content
            .frame(width: max(0, rect.width), height: max(0, rect.height))
            .clipShape(RoundedRectangle(cornerRadius: max(0, corner), style: .continuous))
            .position(x: rect.midX, y: rect.midY)
    }
}
