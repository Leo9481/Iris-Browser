import SwiftUI

extension EnvironmentValues {
    /// Overrides the chrome's ink: a private page's dark chrome uses the
    /// system's white, not the app's warm paper tone.
    @Entry var browserInk: Color?
}

/// How tall the floating chrome is. One source of truth: the rows draw with
/// these values and the page keeps exactly this much clear at the bottom
/// (`MiniBrowserWebView.obscuredContentInsets`), so the two cannot drift.
enum MiniBrowserChromeMetrics {
    /// The navigation bar row (back, address, reload).
    static let navBarHeight: CGFloat = 44
    /// Air between the navigation bar and the dock.
    static let rowSpacing: CGFloat = 8
    /// The dock row. The side buttons are square at this size.
    static let dockHeight: CGFloat = 44
    /// The same row over the overview, where the buttons are all there is.
    static let overviewDockHeight: CGFloat = 48
    /// How much further up the dock sits over the overview.
    static let overviewDockLift: CGFloat = 16
    /// The Private | Tabs switch above the overview's buttons.
    static let overviewSectionHeight: CGFloat = 44
    static let overviewSectionSpacing: CGFloat = 10
    /// The widest the chrome gets. Wider than any iPhone, narrower than the
    /// open iPhone Duo held upright, so on iPad and the Duo it stays a bar
    /// rather than a strip across the screen.
    static let maxWidth: CGFloat = 560

    /// The bar is one row, Safari-style: back/forward, the address pill and
    /// the tabs button side by side.
    static var height: CGFloat { navBarHeight }

    /// Screen bottom to navigation bar top, given the bar's bottom padding.
    static func height(above bottomPadding: CGFloat) -> CGFloat {
        bottomPadding + height
    }
}

/// How a pull upwards on the address bar ended.
struct PagePullEnd {
    let translation: CGSize
    /// Points per second; negative is upwards.
    let velocity: CGFloat
    /// A system gesture or a call took the finger away.
    let cancelled: Bool
}

/// Bottom browser chrome: two rows of floating Liquid Glass, bottom to top.
///
///   [pages] [close] [⋯]  the dock: the open pages, the way out, the menu
///   [navigation bar]   the full-width address bar, handed in as `navBar`
///   [menu panel]       only while the page menu is open: it grows above the bar
///
/// Nothing spans the screen edge to edge and nothing has a hard edge: the page
/// stays visible behind the glass.
struct MiniBrowserChrome<NavBar: View>: View {
    var model: MiniBrowserModel
    var pages: OpenPagesStore
    let space: ZenSpace
    let allSpaces: [ZenSpace]
    /// Whether saving into a space is offered. Signed out the pin tile and its
    /// saved-to row are gone, and the row of page tools closes up.
    var canSave = true
    var onToggleMenu: () -> Void
    /// Closes the mini-browser. The dock's middle control used to be a
    /// placeholder; it is the way out now that there is no sheet to swipe down.
    var onClose: () -> Void
    /// While the address is being typed the bar rides on the keyboard, and the
    /// dock would only sit under the keys: it is dropped then.
    var addressEditing = false
    /// A tapped suggestion goes through the same submit path as typed text.
    var onPickSuggestion: (String) -> Void
    /// A page from the history, picked from the list.
    var onPickVisit: (BrowserVisit) -> Void
    /// Opens the overview of the open pages.
    var onOpenPages: () -> Void
    /// The overview is up. The dock stays in place and its outer controls turn
    /// into the overview's: one set of buttons, never two stacked on each other.
    var overviewShown = false
    /// Whether a page is open behind the overview, so there is a browser to leave.
    var onNewPage: () -> Void = {}
    /// Where the overview's + sits on screen: a new page grows out of it.
    var onNewPageButtonFrame: (CGRect) -> Void = { _ in }
    /// Opens the browser's own history from the overview.
    var onOpenHistory: () -> Void = {}
    var onCloseAll: () -> Void = {}
    /// Leaves the overview for the page it was opened from.
    var onDone: () -> Void = {}
    /// The app's settings, the same sheet as the sidebar's gear.
    var onOpenSettings: () -> Void = {}
    /// Raindrop bookmarks.
    var onOpenBookmarks: () -> Void = {}
    var onOpenDownloads: () -> Void = {}
    /// The menu's Send: the page to another device of the account.
    var onSendToDevice: (SendTabTarget) -> Void = { _ in }
    /// The Private | Tabs switch: true for the private section.
    var onSwitchSection: (Bool) -> Void = { _ in }
    /// An iPhone held sideways: the bar grows a little, and the overview's
    /// buttons stand as a column at the right edge instead of a row.
    var sideways = false
    /// How tall that column may be.
    var overviewColumnHeight: CGFloat = 0
    /// The navigation bar. It stays in place while the menu grows above it.
    @ViewBuilder var navBar: () -> NavBar

    @Environment(\.colorScheme) private var scheme
    @Environment(\.browserInk) private var inkOverride
    /// The app's ink, or the system's white on a private page.
    private var ink: Color { inkOverride ?? Palette.ink(scheme) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @AppStorage(AppLinks.key) private var opensAppLinks = false
    @State private var copyGeneration = 0

    private var controlSide: CGFloat {
        overviewShown ? MiniBrowserChromeMetrics.overviewDockHeight : MiniBrowserChromeMetrics.dockHeight
    }
    /// The glyphs grow with their buttons.
    private var glyphSize: CGFloat { overviewShown ? 19 : 18 }
    /// Menu tiles keep the app's own tile corner.
    private let tileRadius: CGFloat = Palette.liftCornerRadius

    private var motion: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.82)
    }

    /// The suggestion list's motion: short and ease-out, with no bounce, so a
    /// row arriving does not kick the panel. Reduce Motion keeps a quicker
    /// fade and drops the travel.
    private var suggestionMotion: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.26)
    }

    private var menuOpen: Bool { model.menuExpanded }

    /// The kind the next save will use: the setting, unless this account cannot
    /// write normal tabs.

    var body: some View {
        VStack(spacing: MiniBrowserChromeMetrics.rowSpacing) {
            if menuOpen {
                // Its full height when the screen has room; otherwise it
                // stops short of the status bar and scrolls.
                ViewThatFits(in: .vertical) {
                    menuPanel
                    ScrollView {
                        menuPanel
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.immediately)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                }
                    .frame(maxWidth: .infinity)
                    .floatingGlassPanel(cornerRadius: 26)
                    .padding(.top, 12)
                    // Grows out of the bar it sits on: quick, and with enough
                    // travel to read as a card unfolding rather than a fade.
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.88, anchor: .bottom)
                                .combined(with: .opacity),
                            removal: .opacity
                                .combined(with: .scale(scale: 0.95, anchor: .bottom))
                        )
                    )
            }

            // Only while the address field is open. The list grows out of the
            // bar the same way the page menu does, and shares its glass.
            if addressEditing, !model.suggestionRows.isEmpty {
                suggestionList
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
                    .floatingGlassPanel(cornerRadius: 26)
                    .transition(reduceMotion ? AnyTransition.opacity : .asymmetric(
                        insertion: .scale(scale: 0.88, anchor: .bottom)
                            .combined(with: .opacity),
                        removal: .opacity
                            .combined(with: .scale(scale: 0.95, anchor: .bottom))
                    ))
            }

            // One row, Safari-style. The bar stays mounted under the overview's
            // row: a pull on it that opens the overview must not lose its gesture.
            ZStack(alignment: .bottom) {
                HStack(spacing: 8) {
                    navBar()
                    if !addressEditing {
                        tabsButton
                            .transition(.opacity)
                    }
                }
                .opacity(overviewShown ? 0 : 1)
                .allowsHitTesting(!overviewShown)
                .accessibilityHidden(overviewShown)

                if !addressEditing, !sideways {
                    overviewRow
                        .opacity(overviewShown ? 1 : 0)
                        .allowsHitTesting(overviewShown)
                        .accessibilityHidden(!overviewShown)
                }
            }
        }
        // A width the thumbs can span, centred: on a wide display (iPad, the
        // open iPhone Duo), and a little more than upright on a phone held
        // sideways.
        .frame(maxWidth: sideways ? SidewaysLayout.barMaxWidth : MiniBrowserChromeMetrics.maxWidth)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if !addressEditing, sideways {
                overviewColumn
                    // As far past the margin as the Essentials column on
                    // the other side.
                    .offset(x: SidewaysLayout.edgeReach)
                    .opacity(overviewShown ? 1 : 0)
                    .allowsHitTesting(overviewShown)
                    .accessibilityHidden(!overviewShown)
            }
        }
        // No `GlassEffectContainer` around the chrome on purpose. A container
        // merges neighbouring glass into one effect, so as soon as the menu or
        // the suggestion list grows in, the bar and dock that were already on
        // screen change their look. Each control keeps its own `.glassEffect`
        // so the chrome looks the same whatever is open.
        .onChange(of: model.addressText) { _, _ in
            model.refreshSuggestions(isEditing: addressEditing)
        }
        .onChange(of: addressEditing) { _, editing in
            model.refreshSuggestions(isEditing: editing)
        }
        .animation(motion, value: overviewShown)
        .animation(motion, value: model.menuExpanded)
        .animation(motion, value: model.menuSiteSettings)
        // The list arrives on its own, so its own motion is what carries it:
        // the column's height and the rows' opacity together.
        .animation(suggestionMotion, value: model.suggestionRows)
        // Chrome, not content: the rows have fixed 44pt metrics, so type stops
        // at the first accessibility size instead of overflowing the bar.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    // MARK: - Suggestions

    /// Part of the address editing state, not a new layer: the rows use the
    /// same ink and row height as the menu, and the panel sits in the space
    /// above the bar that only exists while typing.
    ///
    /// One list, keyed by what each row says. The model merges the history and
    /// the answer, so the answer arriving can only add a row: a page from the
    /// history keeps its place at the top, and a row that stays is not rebuilt
    /// when the rows around it change.
    private var suggestionList: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.suggestionRows.enumerated()), id: \.element.id) { index, row in
                Button {
                    if let visit = row.visit {
                        onPickVisit(visit)
                    } else {
                        onPickSuggestion(row.text)
                    }
                } label: {
                    suggestionRow(row, last: index == model.suggestionRows.count - 1)
                }
                .buttonStyle(SuggestionPressStyle())
                // Only the rows that come or go fade; the rest stay still.
                .transition(.opacity)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    /// A page prints its name over its address, a search phrase prints alone.
    private func suggestionRow(_ row: AddressSuggestion, last: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: row.visit == nil ? "magnifyingglass" : "clock")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ink.opacity(0.45))
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: row.text)
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(ink)
                    .lineLimit(1)
                if let visit = row.visit {
                    Text(verbatim: visit.displayAddress)
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(ink.opacity(0.6))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if !last {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.leading, 52)
            }
        }
    }

    /// The bar's right end: the open pages, as Safari's two squares.
    private var tabsButton: some View {
        Button(action: onOpenPages) {
            Image(systemName: "square.on.square")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ink.opacity(0.85))
                .frame(width: MiniBrowserChromeMetrics.navBarHeight, height: MiniBrowserChromeMetrics.navBarHeight)
                .contentShape(Circle())
                .hoverEffect(.highlight)
                // Inside the label on purpose: the pressed state has to move
                // the whole button, not only the glyph on it.
                .floatingGlassCapsule()
        }
        .buttonStyle(GlassPressStyle())
        .accessibilityLabel(Text("browser.page_count \(pages.pages.count)"))
    }

    /// The overview's controls: the Private | Tabs switch, and under it the
    /// sidebar, settings and Raindrop on the left, a new page and Done on the
    /// right. The sidebar is only reachable from here.
    private var overviewRow: some View {
        VStack(spacing: MiniBrowserChromeMetrics.overviewSectionSpacing) {
            sectionSwitch
            overviewButtons
        }
    }

    /// Safari's [Private | N Tabs]. The selected side sits on a lighter pill.
    private var sectionSwitch: some View {
        HStack(spacing: 2) {
            sectionSide(title: "Private", selected: pages.showsPrivate) { onSwitchSection(true) }
            sectionSide(
                title: "\(pages.normalPageCount) Tabs",
                selected: !pages.showsPrivate
            ) { onSwitchSection(false) }
        }
        .padding(3)
        .floatingGlassCapsule()
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: pages.showsPrivate)
    }

    /// Sideways: the overview's buttons down the right edge, the Private |
    /// Tabs switch stacked at the top, a new page and Done at the bottom. A
    /// short phone gets smaller buttons, so the column always fits.
    private var overviewColumn: some View {
        // 82 + 8 + 44 × 3 + 8 × 2 + 16 + 44 + 8 + 44, added up: older
        // compilers give up on the sum.
        let roomy: CGFloat = 350
        let compact = overviewColumnHeight < roomy
        let side: CGFloat = compact ? 38 : 44
        let spacing: CGFloat = compact ? 5 : 8
        return VStack(spacing: spacing) {
            VStack(spacing: 2) {
                sectionSide(title: "Private", selected: pages.showsPrivate, stacked: true) { onSwitchSection(true) }
                sectionSide(
                    title: "\(pages.normalPageCount) Tabs",
                    selected: !pages.showsPrivate,
                    stacked: true
                ) { onSwitchSection(false) }
            }
            .padding(3)
            .floatingGlassPanel(cornerRadius: 22)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: pages.showsPrivate)

            overviewCircle(systemName: "sidebar.left", label: "Sidebar", side: side, action: onClose)
            overviewCircle(systemName: "gearshape", label: "Settings", side: side, action: onOpenSettings)
            overviewCircle(systemName: "cloud", label: "Raindrop bookmarks", side: side, action: onOpenBookmarks)
            Spacer(minLength: spacing)
            newPageCircle(side: side)
            Button(action: onDone) {
                Text("common.done")
                    .zenFont(16, weight: .semibold, design: .rounded)
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 14)
                    .frame(width: SidewaysLayout.controlsWidth, height: side)
                    .contentShape(Capsule())
                    .hoverEffect(.highlight)
                    .floatingGlassCapsule()
            }
            .buttonStyle(GlassPressStyle())
        }
        .frame(width: SidewaysLayout.controlsWidth, height: max(0, overviewColumnHeight))
    }

    private func sectionSide(
        title: LocalizedStringKey,
        selected: Bool,
        stacked: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .zenFont(15, weight: .semibold, design: .rounded)
                .foregroundStyle(ink.opacity(selected ? 1 : 0.5))
                .lineLimit(1)
                .minimumScaleFactor(stacked ? 0.7 : 1)
                .padding(.horizontal, stacked ? 8 : 18)
                .frame(width: stacked ? SidewaysLayout.controlsWidth - 6 : nil)
                .frame(height: MiniBrowserChromeMetrics.overviewSectionHeight - 6)
                .background {
                    if selected {
                        Capsule(style: .continuous)
                            .fill(ink.opacity(0.13))
                    }
                }
                .contentShape(Capsule())
                .hoverEffect(.highlight)
        }
        .buttonStyle(GlassPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var overviewButtons: some View {
        HStack(spacing: 10) {
            overviewCircle(systemName: "sidebar.left", label: "Sidebar", action: onClose)
            overviewCircle(systemName: "gearshape", label: "Settings", action: onOpenSettings)
            overviewCircle(systemName: "cloud", label: "Raindrop bookmarks", action: onOpenBookmarks)
            Spacer(minLength: 0)
            newPageButton
            Button(action: onDone) {
                Text("common.done")
                    .zenFont(16, weight: .semibold, design: .rounded)
                    .foregroundStyle(ink)
                    .padding(.horizontal, 20)
                    .frame(height: controlSide)
                    .contentShape(Capsule())
                    .hoverEffect(.highlight)
                    .floatingGlassCapsule()
            }
            .buttonStyle(GlassPressStyle())
        }
        .padding(.horizontal, 4)
    }

    private func overviewCircle(
        systemName: String,
        label: LocalizedStringKey,
        enabled: Bool = true,
        side: CGFloat? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(ink.opacity(enabled ? 1 : 0.35))
                .frame(width: side ?? controlSide, height: side ?? controlSide)
                .contentShape(Circle())
                .hoverEffect(.highlight)
                .floatingGlassCapsule()
        }
        .buttonStyle(GlassPressStyle())
        .disabled(!enabled)
        .accessibilityLabel(Text(label))
    }

    /// A new page. A long press closes everything.
    private var newPageButton: some View { newPageCircle(side: nil) }

    private func newPageCircle(side: CGFloat?) -> some View {
        let side = side ?? controlSide
        return Menu {
            Button(role: .destructive, action: onCloseAll) {
                Label {
                    Text("kept.close_all")
                } icon: {
                    Image(systemName: "xmark")
                }
            }
            .disabled(pages.pages.isEmpty)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(ink)
                .frame(width: side, height: side)
                .contentShape(Circle())
                .hoverEffect(.highlight)
        } primaryAction: {
            onNewPage()
        }
        .floatingGlassCapsule()
        // In the same space as the page's own frame, which is the screen's.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onNewPageButtonFrame($0) }
        .accessibilityLabel(Text("kept.new_page"))
    }

    // MARK: - Expanded menu

    /// The open menu: one glass panel with two pages. Site Settings is the
    /// second one, so opening the site's switches never stacks a sheet on top
    /// of the menu; only the panel's content and height change.
    private var menuPanel: some View {
        VStack(spacing: 0) {
            if model.menuSiteSettings, let host = model.blockingHost {
                siteSettingsPage(host: host)
            } else {
                expandedContent
            }
        }
        .padding(14)
    }

    /// The menu's second page. Its header is a quiet inline nav bar: the
    /// chevron at the leading edge, title and site centred, both a touch
    /// smaller so the row still belongs to the panel. The switches keep the
    /// card they have in Settings.
    private func siteSettingsPage(host: String) -> some View {
        VStack(spacing: 8) {
            siteSettingsHeader(host: host)
            SiteSettingsControls(host: host, permissions: model.sitePermissions, scheme: scheme) {
                model.blockingSettingsDidChange()
            }
        }
    }

    private func siteSettingsHeader(host: String) -> some View {
        ZStack {
            VStack(spacing: 0) {
                Text("browser.site_settings")
                    .zenFont(16, weight: .semibold, design: .rounded)
                    .foregroundStyle(Color.primary)
                Text(blockingSiteKey(host))
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Color.primary.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            // Clear of the chevron on both sides, so a long site name shrinks
            // in the middle instead of running under the button.
            .padding(.horizontal, 52)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            HStack(spacing: 0) {
                Button {
                    withAnimation(motion) { model.closeSiteSettings() }
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(GlyphPressStyle())
                .accessibilityLabel(Text("browser.back"))

                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: 44)
    }

    /// The menu's first page: the blocking status, the page tools, the quick
    /// actions and the save row. Everything inside shares the panel's single
    /// outer inset, so rows, tiles and the pin row start on the same edge on
    /// every side.
    private var expandedContent: some View {
        VStack(spacing: 8) {
            // At the top: the menu grows up from the bar, so this is the far
            // end, where Arc keeps the same status at the bottom of its sheet.
            if model.blockingCard != .hidden {
                blockingCard
            }

            // Translate and dark mode: the page's look, as switches.
            if MiniBrowserModel.canTranslate || WebsiteDarkMode.isAvailable {
                VStack(spacing: 0) {
                    if MiniBrowserModel.canTranslate {
                        translateRow
                    }
                    if WebsiteDarkMode.isAvailable {
                        if MiniBrowserModel.canTranslate { rowDivider }
                        darkModeRows
                    }
                }
                .padding(.horizontal, 14)
                .liftCard(scheme)
            }

            // The camera: ring light and back flash. Then the site's own
            // keeping: a private page's sign-in, or a page's history.
            // The big cards are AnyView: nested whole, the menu's view type
            // got so deep that resolving it ran out of stack and crashed.
            AnyView(VStack(spacing: 0) {
                RingLightMenuRows(ink: ink) {
                    withAnimation(motion) { model.collapseMenu() }
                    RingLight.shared.showsPill = true
                }
                rowDivider
                BackFlashMenuRow(model: model, ink: ink) {
                    withAnimation(motion) { model.collapseMenu() }
                    BackFlash.shared.showsPill = true
                }
                rowDivider
                ScreenRecordingMenuRows(ink: ink) {
                    withAnimation(motion) { model.collapseMenu() }
                    ScreenRecording.shared.isChoosingArea = true
                } onStop: {
                    ScreenRecording.shared.stop { [model] in model.showNotice($0, symbol: "record.circle") }
                }
                rowDivider
                if model.isPrivate {
                    PrivateSignInRow(model: model, ink: ink)
                } else {
                    HistoryAutoDeleteRow(host: model.blockingHost, ink: ink)
                }
            }
            .padding(.horizontal, 14)
            .liftCard(scheme))

            // The page tools, grouped into one card. The rows keep their
            // dividers inside it, so the card reads as a list rather than
            // four chips.
            AnyView(VStack(spacing: 0) {
                if pages.keepsOnlyChosenPages {
                    keepRow
                    rowDivider
                }
                copyRow
                rowDivider
                readerRow
                rowDivider
                desktopRow
                rowDivider
                appLinksRow
                rowDivider
                zoomRow
                rowDivider
                historyRow
                rowDivider
                forgetSiteRow
                rowDivider
                downloadsRow
                rowDivider
                pageMediaRow
                rowDivider
                homeScreenRow
            }
            .padding(.horizontal, 14)
            .liftCard(scheme))

            // Its own card: one destination, not a group.
            siteSettingsRow
                .liftCard(scheme)

            // The buttons of the installed browser extensions (iOS 18.4+).
            if WebExtensions.isSupported, !WebExtensionStore.shared.extensions.isEmpty {
                AnyView(WebExtensionMenuRows(model: model, scheme: scheme) {
                    withAnimation(motion) { model.collapseMenu() }
                })
            }

            if !BrowserVPN.shared.usableProfiles.isEmpty {
                AnyView(VStack(spacing: 0) {
                    vpnRow
                    if BrowserVPN.shared.isEnabled, let host = model.blockingHost {
                        rowDivider
                            .padding(.horizontal, 14)
                        vpnSkipRow(host)
                            .padding(.horizontal, 14)
                    }
                }
                .liftCard(scheme))
            }

            actionRow

        }
    }

    /// Bottom row, trailing edge first for the thumb: Pin sits on the right.
    /// Left to right: Find, Share, Open, Pin.
    private var actionRow: some View {
        HStack(spacing: 8) {
            tile(
                systemName: "magnifyingglass",
                title: "browser.find_short",
                accessibility: "browser.find_on_page"
            ) {
                withAnimation(motion) {
                    model.presentFindOnPage()
                }
            }
            shareTile
            tile(
                systemName: "safari",
                title: "browser.open_short",
                accessibility: "browser.open_in_browser"
            ) {
                model.openCurrentInExternalBrowser()
                withAnimation(motion) {
                    model.collapseMenu()
                }
            }
            tile(
                systemName: "paperplane",
                title: "Send",
                accessibility: "Send to Device",
                enabled: model.effectiveURL != nil && model.pageError == nil
            ) {
                guard let url = model.effectiveURL else { return }
                let title = PageTitle.headline(model.pageTitle, url: url)
                withAnimation(motion) { model.collapseMenu() }
                onSendToDevice(SendTabTarget(url: url, title: title))
            }
            essentialTile
        }
    }

    /// Pin: the page becomes one of the browser's Essentials (the tab moves
    /// to the panel at the top of the tab overview), or stops being one.
    /// Normal tabs only: Essentials don't show in the private section.
    @ViewBuilder
    private var essentialTile: some View {
        let isEssential = pages.isEssential(model)
        tile(
            systemName: isEssential ? "pin.slash" : "pin",
            title: isEssential ? "Unpin" : "Pin",
            accessibility: isEssential ? "Remove from Essentials" : "Add to Essentials",
            enabled: !model.isPrivate && model.effectiveURL != nil && model.pageError == nil
        ) {
            let changed = pages.toggleEssential(for: model)
            withAnimation(motion) { model.collapseMenu() }
            if !changed, !isEssential, BrowserEssentials.shared.isFull {
                model.showNotice(String(localized: "Essentials are full: remove one to add another (20 at most)."), symbol: "pin")
            } else if changed {
                model.showNotice(
                    isEssential ? String(localized: "Removed from Essentials") : String(localized: "Added to Essentials"),
                    symbol: isEssential ? "pin.slash" : "pin.fill"
                )
            }
        }
    }

    @ViewBuilder
    /// The system share sheet, which also carries Print for the page, as in
    /// Safari: the menu keeps no print row of its own.
    private var shareTile: some View {
        if model.effectiveURL != nil {
            Button {
                model.presentShare()
            } label: {
                tileLabel(systemName: "square.and.arrow.up", title: "browser.share")
            }
            .buttonStyle(CardPressStyle())
            .accessibilityLabel(Text("browser.share"))
        } else {
            tileLabel(systemName: "square.and.arrow.up", title: "browser.share")
                .opacity(0.4)
        }
    }

    private func tile(
        systemName: String,
        title: LocalizedStringKey,
        accessibility: LocalizedStringKey,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            tileLabel(systemName: systemName, title: title)
        }
        .buttonStyle(CardPressStyle())
        .disabled(!enabled || model.effectiveURL == nil)
        .accessibilityLabel(Text(accessibility))
    }

    private func tileLabel(systemName: String, title: LocalizedStringKey) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemName)
                .font(.system(size: 20, weight: .semibold))
                .frame(height: 24)
            Text(title)
                .zenFont(11, weight: .semibold, design: .rounded)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(ink.opacity(0.85))
        .frame(maxWidth: .infinity)
        .frame(height: 60)
        .background(
            Palette.lift(scheme),
            in: RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
        )
        .glassRim(cornerRadius: tileRadius)
    }

    /// With "Keep only chosen pages" on: keeps this page. Tap Kept to let it go.
    private var keepRow: some View {
        let page = pages.active
        let kept = page?.isKept ?? false
        return Button {
            guard let page else { return }
            pages.toggleKeep(page.id)
            Task { _ = await pages.capture(page) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kept ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                Text(kept ? "browser.kept" : "browser.keep_page")
                    .zenFont(16, weight: .medium, design: .rounded)
                Spacer(minLength: 0)
                if kept {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            .foregroundStyle(kept ? ink : Color.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(page.map(pages.canKeep) != true)
    }

    private var copyRow: some View {
        Button {
            guard model.copyCurrentLink() else { return }
            copyGeneration += 1
            copied = true
            let generation = copyGeneration
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                guard generation == copyGeneration else { return }
                copied = false
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: copied ? "checkmark" : "link")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(copied ? ink : Color.primary)
                Text(copied ? "browser.copied" : "browser.copy_link")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(copied ? ink : Color.primary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(model.effectiveURL == nil)
    }

    /// Translates the page into the reader's language on the device, in place.
    /// Off puts the original text back.
    private var translateRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "translate")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("Translate page")
                    .zenFont(16, weight: .medium, design: .rounded)
                if let note = translationNote {
                    Text(verbatim: note)
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if model.translation == .working {
                ProgressView()
                    .controlSize(.small)
            }
            Toggle(
                "",
                isOn: Binding(
                    get: { model.isTranslationOn },
                    set: { _ in model.toggleTranslation() }
                )
            )
            .labelsHidden()
            .tint(ink)
        }
        .foregroundStyle(Color.primary)
        .frame(minHeight: 44)
        .disabled(model.effectiveURL == nil)
    }

    private var translationNote: String? {
        switch model.translation {
        case .sameLanguage: return String(localized: "This page is already in your language.")
        case .failed(let message): return message
        default: return nil
        }
    }

    /// Dark mode for every website, and the same switch for the site on screen.
    @ViewBuilder
    private var darkModeRows: some View {
        // The setting is stored outside the model; this redraws the rows
        // when it changes.
        let _ = model.darkModeGeneration
        HStack(spacing: 12) {
            Image(systemName: "moon")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
            Text("Dark mode for websites")
                .zenFont(16, weight: .medium, design: .rounded)
                .lineLimit(2)
            Spacer(minLength: 8)
            Toggle(
                "",
                isOn: Binding(
                    get: { WebsiteDarkMode.isEnabled },
                    set: { on in
                        WebsiteDarkMode.isEnabled = on
                        for page in pages.allPages { page.model.applyWebsiteDarkMode() }
                        model.darkModeGeneration += 1
                    }
                )
            )
            .labelsHidden()
            .tint(ink)
        }
        .foregroundStyle(Color.primary)
        .frame(minHeight: 44)

        if WebsiteDarkMode.isEnabled, let host = model.blockingHost {
            rowDivider
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                Text("On for \(MiniBrowserTopBar.domain(of: model.effectiveURL))")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { !WebsiteDarkMode.isOff(forHost: host) },
                        set: { on in
                            WebsiteDarkMode.setOff(!on, forHost: host)
                            model.applyWebsiteDarkMode()
                        }
                    )
                )
                .labelsHidden()
                .tint(ink)
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44)
        }
    }

    /// The browser's own history. It used to sit on the overview's left button.
    private var historyRow: some View {
        Button {
            withAnimation(motion) { model.collapseMenu() }
            onOpenHistory()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("history.title")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
    }

    /// Everything the browser keeps of this site and its subdomains: asks
    /// first, in a notice, as the menu closes.
    private var forgetSiteRow: some View {
        Button {
            withAnimation(motion) { model.collapseMenu() }
            model.offerToForgetSite()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("Forget this site")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(model.forgettableSite == nil || model.pageError != nil)
    }

    /// Add to Home Screen: a Web Clip for the page, installed through Settings
    /// (Apple keeps the share sheet's own option to entitled browsers).
    private var homeScreenRow: some View {
        Button {
            withAnimation(motion) { model.collapseMenu() }
            WebClip.offer(for: model)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "plus.app")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("Add to Home Screen")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(model.effectiveURL == nil || model.pageError != nil)
    }

    /// Every download since the app started, in its own panel.
    private var downloadsRow: some View {
        Button {
            withAnimation(motion) { model.collapseMenu() }
            onOpenDownloads()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("Downloads")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
                ActiveDownloadCount()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
    }

    /// The page's videos, streams and file links, ready to download.
    private var pageMediaRow: some View {
        Button {
            withAnimation(motion) { model.collapseMenu() }
            model.showsPageMedia = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "film.stack")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("Videos and links")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
                if !model.pageMedia.isEmpty {
                    Text(verbatim: "\(model.pageMedia.count)")
                        .zenFont(13, weight: .semibold, design: .rounded)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .monospacedDigit()
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(model.effectiveURL == nil)
    }

    /// Lifts the article out of the page. Same shape as the other rows.
    private var readerRow: some View {
        Button {
            model.toggleReader()
            withAnimation(motion) {
                model.collapseMenu()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "doc.plaintext")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("browser.reader")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                if model.readerLoading {
                    ProgressView()
                        .controlSize(.small)
                } else if model.readerArticle != nil {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ink)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(model.effectiveURL == nil || model.readerLoading)
    }

    private var desktopRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
            Text("browser.desktop_site")
                .zenFont(16, weight: .medium, design: .rounded)
                .lineLimit(2)
            Spacer(minLength: 8)
            Toggle(
                "",
                isOn: Binding(
                    get: { model.requestsDesktopSite },
                    set: { _ in model.toggleDesktopSite() }
                )
            )
            .labelsHidden()
            .tint(ink)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    /// "Open links in apps": off, pages never open apps; on, a tap opens the
    /// app that claims a link, buttons included (see `AppLinks`).
    private var appLinksRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
            Text("Open links in apps")
                .zenFont(16, weight: .medium, design: .rounded)
                .lineLimit(2)
            Spacer(minLength: 8)
            Toggle("", isOn: $opensAppLinks)
                .labelsHidden()
                .tint(ink)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .onChange(of: opensAppLinks) { _, _ in AppServices.haptics.selectionChanged() }
    }

    private var zoomRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "textformat.size")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
            Text("browser.page_zoom")
                .zenFont(16, weight: .medium, design: .rounded)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 8)
            HStack(spacing: 0) {
                zoomStepButton(systemName: "minus", label: "browser.zoom_out", enabled: model.canZoomOut) {
                    model.zoomOut()
                }
                Button {
                    model.resetPageZoom()
                } label: {
                    Text(MiniBrowserTools.zoomPercentLabel(model.pageZoom))
                        .zenFont(15, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                        .fixedSize()
                        .frame(minWidth: 52)
                        .frame(height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CardPressStyle())
                .disabled(!model.canResetZoom)
                .accessibilityLabel(
                    model.canResetZoom
                        ? Text("browser.zoom_reset")
                        : Text(verbatim: MiniBrowserTools.zoomPercentLabel(model.pageZoom))
                )
                zoomStepButton(systemName: "plus", label: "browser.zoom_in", enabled: model.canZoomIn) {
                    model.zoomIn()
                }
            }
            .padding(2)
            .background(
                Color.primary.opacity(scheme == .dark ? 0.12 : 0.06),
                in: Capsule()
            )
        }
        .frame(minHeight: 44)
    }

    private func zoomStepButton(
        systemName: String,
        label: LocalizedStringKey,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 36, height: 32)
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
                .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(!enabled)
        .accessibilityLabel(Text(label))
    }

    /// The blocked count, or what blocking does on this page, with what a tap does.
    /// Its own card above the page tools, so the status reads as one of the
    /// menu's surfaces and the icon lines up with the rows below it.
    @ViewBuilder
    private var blockingCard: some View {
        let card = model.blockingCard
        Button {
            withAnimation(motion) { model.tapBlockingCard() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: card.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    card.title
                        .zenFont(16, weight: .medium, design: .rounded)
                        .foregroundStyle(Color.primary)
                    Text(card.detail)
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Color.primary.opacity(0.6))
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .liftCard(scheme)
    }

    private var siteSettingsRow: some View {
        Button {
            withAnimation(motion) { model.openSiteSettings() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("browser.site_settings")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.35))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardPressStyle())
        .disabled(model.blockingHost == nil)
    }

    /// The browser VPN at a glance: off, or the profile in use, and a menu
    /// to switch. Only there once a profile has servers.
    @ViewBuilder
    private var vpnRow: some View {
        let vpn = BrowserVPN.shared
        let current = vpn.isEnabled ? vpn.activeProfile?.name : nil
        Menu {
            Button {
                vpn.isEnabled = false
            } label: {
                if current == nil {
                    Label("Off", systemImage: "checkmark")
                } else {
                    Text("Off")
                }
            }
            ForEach(vpn.usableProfiles) { profile in
                Button {
                    vpn.use(profile.id)
                } label: {
                    if vpn.isEnabled, profile.id == vpn.activeProfile?.id {
                        Label(profile.name, systemImage: "checkmark")
                    } else {
                        Text(verbatim: profile.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: current == nil ? "lock.shield" : "lock.shield.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                    .foregroundStyle(Color.primary)
                Text("VPN")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Text(verbatim: vpnStatusText(vpn, current: current))
                    .zenFont(15, design: .rounded)
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.35))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .buttonStyle(CardPressStyle())
    }

    /// "Skip the VPN on this site", under the VPN while it's on: the site
    /// goes out directly (`BrowserVPN.skippedSites`; listed and explained on
    /// the VPN page).
    private func vpnSkipRow(_ host: String) -> some View {
        let site = BrowserVPN.siteKey(of: host)
        return HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("Skip the VPN on this site")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .lineLimit(2)
                Text(verbatim: site)
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { BrowserVPN.shared.skips(host: host) },
                set: {
                    BrowserVPN.shared.setSkips($0, host: host)
                    model.vpnSkipChanged()
                }
            ))
            .labelsHidden()
            .tint(ink)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .onChange(of: BrowserVPN.shared.skips(host: host)) { _, _ in AppServices.haptics.selectionChanged() }
    }

    private func vpnStatusText(_ vpn: BrowserVPN, current: String?) -> String {
        guard let current else { return String(localized: "Off") }
        if case .connecting = vpn.status { return "\(current)\u{2026}" }
        return current
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 36)
    }
}

/// Press feedback for the address area. It is not a pill of its own: a very
/// light fill behind the title, no scale, so the row does not jump.
private struct AddressPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.07 : 0))
                    .padding(.vertical, 3)
            )
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// Press feedback for a glass control: the whole pill answers the finger, not
/// only the glyph printed on it. Same values as the app's other buttons.
private struct GlassPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pressedFeedback(
            isPressed: configuration.isPressed,
            reduceMotion: reduceMotion
        )
    }
}

/// Press feedback for a control with no surface of its own: a soft fill behind
/// the glyph, so the touch target is visible on the bar.
private struct GlyphPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.10 : 0))
            )
            .pressedFeedback(
                isPressed: configuration.isPressed,
                reduceMotion: reduceMotion
            )
    }
}

/// Press feedback for rows inside the bar: a soft fill and a small dim, since
/// the row already sits on the panel's own surface.
private struct CardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.08) : Color.clear)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// Highlight on touch-down. The row stays full width, so it does not scale.
private struct SuggestionPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.08) : Color.clear)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// How a swipe on the address bar ended.
struct PageSwipeEnd {
    enum Target: Equatable {
        case stay
        case page(String)
        case newPage
    }

    let target: Target
    /// Where the current page leaves to: -1 left, 1 right.
    let direction: CGFloat
    /// The finger's speed at release, in points per second.
    let velocity: CGFloat
}

/// Loading fills the whole bar from the left. A line on its edge would never
/// sit right against the capsule's curve. However the load ends, the fill first
/// reaches the end of the bar and only then fades away.
/// Reads the load straight from the page's model: progress ticks many times
/// a second while a page loads, and only this fill needs to redraw for them,
/// not the whole bar.
private struct LoadingFill: View {
    let model: MiniBrowserModel
    let tint: Color

    private var isLoading: Bool { model.isLoading }
    private var progress: Double { model.estimatedProgress }

    @State private var shown: Double = 0
    @State private var opacity: Double = 0
    /// Tells a finish apart from a load that started while it was running.
    @State private var run = 0

    var body: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(tint)
                .frame(width: proxy.size.width * shown)
        }
        .opacity(opacity)
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .onChange(of: isLoading, initial: true) { _, loading in
            if loading {
                start()
            } else if opacity > 0 {
                finish()
            }
        }
        .onChange(of: progress) { _, next in
            guard isLoading, next > shown else { return }
            withAnimation(.easeOut(duration: 0.25)) { shown = next }
        }
    }

    private func start() {
        run += 1
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            shown = 0
            opacity = 1
        }
        withAnimation(.easeOut(duration: 0.25)) { shown = progress < 1 ? progress : 0 }
    }

    private func finish() {
        run += 1
        let current = run
        withAnimation(.easeOut(duration: 0.28)) {
            shown = 1
        } completion: {
            guard current == run else { return }
            withAnimation(.easeOut(duration: 0.3)) {
                opacity = 0
            } completion: {
                guard current == run else { return }
                shown = 0
            }
        }
    }
}

// MARK: - Top bar

/// Full-width navigation bar over the page: back, forward, the address and the
/// reload. Same glass as the dock below.
struct MiniBrowserTopBar: View {
    var model: MiniBrowserModel
    var page: OpenPage?
    var pages: OpenPagesStore
    var addressEditing: Bool
    @Binding var isAddressFocused: Bool
    /// How far the swipe between pages has moved the page.
    @Binding var swipeOffset: CGFloat
    /// One page plus the gap: the distance the page travels in a full swipe.
    var pageSpan: CGFloat
    var onBeginAddressEdit: () -> Void
    var onCancel: () -> Void
    var onSubmit: () -> Void
    /// Back with nothing left to go back to, on a page a link opened.
    var onReturnToOpener: () -> Void
    var onSwipeStart: () -> Void
    var onSwipeEnd: (PageSwipeEnd) -> Void
    /// A pull upwards on the bar, the home-bar gesture that opens the pages.
    /// The page follows the finger from the first point on.
    var onPullStart: () -> Void = {}
    var onPullChange: (CGSize) -> Void = { _ in }
    var onPullEnd: (PagePullEnd) -> Void = { _ in }
    /// The page menu, from the ☰ at the pill's start.
    var onToggleMenu: () -> Void = {}
    /// Fullscreen, from the ⤢ next to it: the bars go away.
    var onFullscreen: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.browserInk) private var inkOverride
    /// The app's ink, or the system's white on a private page.
    private var ink: Color { inkOverride ?? Palette.ink(scheme) }
    /// A swipe is under way; the address under the finger must not open.
    @State private var swiping = false
    /// A pull upwards is under way.
    @State private var pulling = false
    /// Where the pull took over, so the page does not jump by the distance
    /// the gesture needed to recognise itself.
    @State private var pullOrigin: CGSize = .zero
    /// Resets when the drag ends in any way. A system gesture or a call ends
    /// it without `onEnded`, and the page must not stay where it was left.
    @GestureState private var fingerDown = false
    @State private var swipeLetGo = false
    @State private var barWidth: CGFloat = 0

    private let barHeight: CGFloat = MiniBrowserChromeMetrics.navBarHeight
    /// Space between the bar and the next page's bar while swiping.
    private let peekGap: CGFloat = 12

    var body: some View {
        if addressEditing {
            // Safari's editing state: the field is one capsule and the close
            // control is its own circle beside it, not a glyph inside the field.
            HStack(spacing: 8) {
                editor
                closeCircle
            }
        } else {
            HStack(spacing: 8) {
                backForward
                addressPill
            }
        }
    }

    /// Back, and forward only once there is a page to go forward to.
    private var backForward: some View {
        HStack(spacing: 0) {
            iconButton(
                systemName: "chevron.backward",
                label: "browser.back",
                enabled: model.canGoBack || page?.openerID != nil
            ) {
                if model.canGoBack { model.goBack() } else { onReturnToOpener() }
            }
            if model.canGoForward {
                iconButton(systemName: "chevron.forward", label: "browser.forward", enabled: true) {
                    model.goForward()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .frame(height: barHeight)
        .floatingGlassCapsule()
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.canGoForward)
    }

    private var addressPill: some View {
        navigationRow
                .padding(.horizontal, 4)
                .frame(height: barHeight)
                .background {
                    LoadingFill(model: model, tint: ink.opacity(0.1))
                    // A page brings its own load: nothing carries over a switch.
                    .id(page?.id)
                }
                .floatingGlassCapsule()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
                .offset(x: barOffset)
                .background { peekBars }
                .simultaneousGesture(swipeGesture)
                .onChange(of: fingerDown) { _, down in
                    guard !down else {
                        swipeLetGo = false
                        return
                    }
                    if pulling, !swipeLetGo {
                        pulling = false
                        onPullEnd(PagePullEnd(translation: .zero, velocity: 0, cancelled: true))
                    }
                    guard swiping, !swipeLetGo else { return }
                    swiping = false
                    onSwipeEnd(PageSwipeEnd(target: .stay, direction: swipeOffset < 0 ? -1 : 1, velocity: 0))
                }
    }

    // MARK: - Swipe between pages

    /// The bar and the page travel the same share of their own width, so they
    /// reach the end together while the bar stays under the finger.
    private var barSpan: CGFloat { barWidth + peekGap }
    private var barOffset: CGFloat {
        pageSpan > 0 ? swipeOffset * barSpan / pageSpan : swipeOffset
    }

    /// Past the last page there is a new one, as in Safari. Not from a page
    /// that is itself still empty.
    private var offersNewPage: Bool { pages.neighbours.next == nil && model.pageURL != nil }

    /// The neighbours' bars wait just off the edges and follow the finger.
    @ViewBuilder
    private var peekBars: some View {
        if swipeOffset != 0 {
            let neighbours = pages.neighbours
            ZStack {
                if let previous = neighbours.previous {
                    peekBar(previous).offset(x: barOffset - barSpan)
                }
                if let next = neighbours.next {
                    peekBar(next).offset(x: barOffset + barSpan)
                } else if offersNewPage, barOffset < 0 {
                    newPagePill
                }
            }
        }
    }

    /// Past the last page there is nothing to show an address for: a pill opens
    /// in the space the bar leaves behind, as wide as the finger has pulled it.
    private var newPagePill: some View {
        let width = max(0, -barOffset - peekGap)
        return Image(systemName: "plus")
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(ink.opacity(0.85))
            .opacity(min(1, width / 90))
            .frame(width: width, height: barHeight)
            .floatingGlassCapsule()
            .offset(x: barWidth / 2 + peekGap + barOffset + width / 2)
            .allowsHitTesting(false)
    }

    /// The whole bar of the page coming in, drawn exactly like the real one:
    /// when the swipe ends, the real bar takes over without a visible change.
    private func peekBar(_ page: OpenPage) -> some View {
        return HStack(spacing: 0) {
            peekGlyph("line.3.horizontal", enabled: true)
            peekGlyph("arrow.up.left.and.arrow.down.right", enabled: true)
            Text(Self.domain(of: page.url))
                .zenFont(15, weight: .semibold, design: .rounded)
                .foregroundStyle(ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
            peekGlyph("cloud", enabled: false)
            peekGlyph("arrow.clockwise", enabled: true)
        }
        .padding(.horizontal, 4)
        .frame(width: barWidth, height: barHeight)
        .floatingGlassCapsule()
        .allowsHitTesting(false)
    }

    /// The same slot the real pill's glyphs take, so the bar that slides in
    /// matches the one it replaces.
    private func peekGlyph(_ systemName: String, enabled: Bool) -> some View {
        Image(systemName: systemName)
            .font(.system(size: Self.pillGlyphSize, weight: .semibold))
            .foregroundStyle(ink.opacity(enabled ? 0.85 : 0.3))
            .frame(width: Self.pillSlot, height: barHeight)
    }

    /// Tight slots, so the domain keeps as much of the pill as it can.
    private static let pillSlot: CGFloat = 34
    private static let pillGlyphSize: CGFloat = 16

    /// What the pill prints: the site's domain, as Safari does.
    static func domain(of url: URL?) -> String {
        guard let url, let host = url.host(), !host.isEmpty else {
            return String(localized: "browser.search_placeholder")
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var swipeGesture: some Gesture {
        // Global: the bar itself moves and shrinks under the finger.
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($fingerDown) { _, down, _ in down = true }
            .onChanged { value in
                let width = value.translation.width
                let height = value.translation.height
                if !swiping, !pulling {
                    // Up with the bar belongs to the pages, the way the home
                    // bar opens the app switcher. Sideways switches pages.
                    if height < 0, abs(height) > abs(width) {
                        pulling = true
                        pullOrigin = value.translation
                        onPullStart()
                    } else if abs(width) > abs(height) * 1.2 {
                        swiping = true
                        onSwipeStart()
                    } else {
                        return
                    }
                }
                if pulling {
                    onPullChange(CGSize(
                        width: width - pullOrigin.width,
                        height: height - pullOrigin.height
                    ))
                    return
                }
                let neighbours = pages.neighbours
                let hasTarget = width < 0
                    ? neighbours.next != nil || offersNewPage
                    : neighbours.previous != nil
                // Page and finger move as one. With nothing that way the page
                // gives a little and comes back.
                let scale = barSpan > 0 ? pageSpan / barSpan : 1
                swipeOffset = width * (hasTarget ? scale : 0.2)
            }
            .onEnded { value in
                if pulling {
                    swipeLetGo = true
                    // A beat later: the bar travels with the finger, so the
                    // address button still sees this as a tap on itself.
                    DispatchQueue.main.async { pulling = false }
                    onPullEnd(PagePullEnd(
                        translation: CGSize(
                            width: value.translation.width - pullOrigin.width,
                            height: value.translation.height - pullOrigin.height
                        ),
                        velocity: value.velocity.height,
                        cancelled: false
                    ))
                    return
                }
                guard swiping else { return }
                swipeLetGo = true
                let neighbours = pages.neighbours
                let width = value.translation.width
                let flung = value.predictedEndTranslation.width
                let target: PageSwipeEnd.Target
                switch width < 0 {
                case true: target = neighbours.next.map { .page($0.id) } ?? (offersNewPage ? .newPage : .stay)
                case false: target = neighbours.previous.map { .page($0.id) } ?? .stay
                }
                let passedHalf = abs(width) > barWidth * 0.5
                let thrownThatWay = abs(flung) > barWidth * 0.5 && (flung < 0) == (width < 0)
                onSwipeEnd(PageSwipeEnd(
                    target: passedHalf || thrownThatWay ? target : .stay,
                    direction: width < 0 ? -1 : 1,
                    velocity: value.velocity.width
                ))
                DispatchQueue.main.async { swiping = false }
            }
    }

    /// The pill: ☰ menu, ⤢ fullscreen, the domain, ☁ Raindrop, reload.
    private var navigationRow: some View {
        HStack(spacing: 0) {
            pillButton(
                systemName: "line.3.horizontal",
                label: model.menuExpanded ? "browser.close_menu" : "browser.more"
            ) {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) { onToggleMenu() }
            }
            pillButton(systemName: "arrow.up.left.and.arrow.down.right", verbatimLabel: "Fullscreen") {
                guard !swiping, !pulling else { return }
                onFullscreen()
            }

            Button {
                guard !swiping, !pulling else { return }
                onBeginAddressEdit()
            } label: {
                HStack(spacing: 4) {
                    if model.effectiveURL?.scheme?.lowercased() == "http", model.pageError == nil {
                        // An unencrypted page must not look like a trusted one.
                        Image(systemName: "lock.open")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ink.opacity(0.85))
                    }
                    Text(Self.domain(of: model.effectiveURL))
                        .zenFont(15, weight: .semibold, design: .rounded)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            // The icon is the only sign of an encrypted page, so VoiceOver
            // hears it too (Android's padlock says the same to TalkBack).
            .accessibilityValue(Text(connectionLabel ?? ""))
            .buttonStyle(AddressPressStyle())
            // The page's own title, so the collapsed bar does not hide where
            // the reader is; only an empty title falls back to the prompt.
            .accessibilityLabel(
                Text(displayTitle.isEmpty ? String(localized: "browser.search_placeholder") : displayTitle)
            )

            raindropButton

            pillButton(
                systemName: model.isLoading ? "xmark" : "arrow.clockwise",
                label: model.isLoading ? "browser.stop" : "browser.reload"
            ) {
                if model.isLoading { model.stopLoading() } else { model.reload() }
            }
        }
    }

    /// ☁: a tap saves the page to the chosen collection (or takes it out
    /// again); a long press picks the collection.
    private var raindropButton: some View {
        let raindrop = RaindropSettings.shared
        let saved = model.raindropID != nil
        return Menu {
            Button("Unsorted") { model.saveToRaindrop(collection: RaindropCollection.unsorted) }
            RaindropCollectionMenu(collections: raindrop.collections) { model.saveToRaindrop(collection: $0) }
        } label: {
            Image(systemName: saved ? "cloud.fill" : "cloud")
                .font(.system(size: Self.pillGlyphSize, weight: .semibold))
                // Greyed like the other unavailable buttons on a private tab.
                .foregroundStyle(ink.opacity(model.isPrivate ? 0.3 : model.raindropSaving ? 0.35 : 0.85))
                .frame(width: Self.pillSlot, height: barHeight)
                .contentShape(Rectangle())
                .hoverEffect(.highlight)
        } primaryAction: {
            model.toggleRaindrop()
        }
        .menuStyle(.button)
        // As written, top to bottom: from a button at the bottom of the
        // screen iOS would otherwise turn the list upside down.
        .menuOrder(.fixed)
        .buttonStyle(GlyphPressStyle())
        .disabled(model.isPrivate)
        .accessibilityLabel(saved ? Text("Remove from Raindrop") : Text("Save to Raindrop"))
        // The collections for the menu, once: Raindrop counts every request.
        .task(id: raindrop.isConnected) {
            if raindrop.collections.isEmpty { await raindrop.refreshCollections() }
        }
    }

    private func pillButton(
        systemName: String,
        label: LocalizedStringKey? = nil,
        verbatimLabel: String? = nil,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: Self.pillGlyphSize, weight: .semibold))
                .foregroundStyle(ink.opacity(enabled ? 0.85 : 0.3))
                .frame(width: Self.pillSlot, height: barHeight)
                .contentShape(Rectangle())
                .hoverEffect(.highlight)
        }
        .buttonStyle(GlyphPressStyle())
        .disabled(!enabled)
        .accessibilityLabel(label.map { Text($0) } ?? Text(verbatim: verbatimLabel ?? ""))
    }

    private var displayTitle: String {
        let title = model.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        let host = model.pageHost
        return host.isEmpty ? String(localized: "browser.search_placeholder") : host
    }

    /// Whether the page came over an encrypted connection, for VoiceOver.
    /// An error page (a bad certificate among them) made no connection to
    /// vouch for, so it says nothing.
    private var connectionLabel: String? {
        guard model.pageError == nil else { return nil }
        switch model.effectiveURL?.scheme?.lowercased() {
        case "https": return String(localized: "browser.connection_secure")
        case "http": return String(localized: "browser.connection_insecure")
        default: return nil
        }
    }

    private var siteIcon: some View {
        Group {
            if let url = model.effectiveURL, url.scheme?.lowercased() == "http" {
                // An unencrypted page must not look like a trusted one: an
                // open padlock instead of its icon, as on Android.
                Image(systemName: "lock.open")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.85))
            } else if let url = model.effectiveURL, url.scheme == "https" {
                Favicon(urlString: url.absoluteString, size: 16)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.55))
            }
        }
        .frame(width: 22, height: 22)
    }

    private func iconButton(
        systemName: String,
        label: LocalizedStringKey,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ink.opacity(enabled ? 0.85 : 0.3))
                .frame(width: 32, height: barHeight - 8)
                // The glyph keeps its slot; the button around it takes the
                // platform's least touch target, filling the bar's height.
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlyphPressStyle())
        .disabled(!enabled)
        .accessibilityLabel(Text(label))
    }

    private var editor: some View {
        HStack(spacing: 0) {
            NativeAddressField(
                text: Binding(get: { model.addressText }, set: { model.addressText = $0 }),
                placeholder: String(localized: "browser.search_placeholder"),
                ink: UIColor(ink),
                // The system tint, so caret and selection use the usual iOS accent.
                caret: UIColor.tintColor,
                isFocused: isAddressFocused,
                onSubmit: onSubmit,
                onFocusChange: { focused in isAddressFocused = focused }
            )
            // Private tabs have their own section in the overview now, so a
            // new page no longer offers to turn private here.
            if !model.addressText.isEmpty {
                clearButton
            }
        }
        .padding(.leading, 16)
        // The clear glyph ends on the same inset the text starts on. The
        // button fills the pill's end, so the target stays large without the
        // air that made the right side look wider.
        .padding(.trailing, 2)
        .frame(height: barHeight)
        .floatingGlassCapsule()
        .accessibilityLabel(Text("browser.search_placeholder"))
        .onAppear {
            // The field is created before it can become first responder.
            DispatchQueue.main.async {
                guard addressEditing else { return }
                isAddressFocused = true
            }
        }
    }

    /// Clears the address while typing. Drawn here rather than by the text
    /// field: the system button brings its own trailing inset inside the
    /// field, which left a wider gap on that side than the text has on the
    /// other, and its touch area is only as big as its glyph.
    private var clearButton: some View {
        Button {
            model.addressText = ""
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(ink.opacity(0.35))
                // A full-height slot in the capsule's round end: 44pt of
                // target, with the glyph in the middle of it.
                .frame(width: barHeight, height: barHeight)
                .contentShape(Circle())
                .hoverEffect(.highlight)
        }
        .buttonStyle(GlyphPressStyle())
        .accessibilityLabel(Text("browser.clear_search"))
    }

    /// Open eyes for a normal page; lowered lids once it is private. The
    /// field is short, so no label: the private page says so behind it.
    private var incognitoButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) {
                model.setPrivate(!model.isPrivate)
            }
            AppServices.haptics.selectionChanged()
        } label: {
            Group {
                if model.isPrivate {
                    Image("incognito")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 18)
                } else {
                    Image(systemName: "eyes")
                        .font(.system(size: 17, weight: .semibold))
                }
            }
            .foregroundStyle(ink.opacity(model.isPrivate ? 0.8 : 0.4))
            .transition(.opacity)
            .frame(width: barHeight, height: barHeight)
            .contentShape(Circle())
            .hoverEffect(.highlight)
        }
        .buttonStyle(GlyphPressStyle())
        .accessibilityLabel(Text("browser.incognito"))
        .accessibilityAddTraits(model.isPrivate ? .isSelected : [])
        .accessibilityHint(Text("browser.incognito.hint"))
    }

    /// The way out of editing. Safari keeps it outside the field, as a circle.
    private var closeCircle: some View {
        Button(action: onCancel) {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ink.opacity(0.8))
                .frame(width: barHeight, height: barHeight)
                .contentShape(Circle())
                .hoverEffect(.highlight)
                .floatingGlassCapsule()
        }
        .buttonStyle(GlassPressStyle())
        .accessibilityLabel(Text("common.cancel"))
    }
}

private extension BlockingCard {
    var symbol: String {
        switch self {
        case .blocked, .hidden: return "checkmark.shield"
        case .showingOriginal: return "arrow.counterclockwise"
        case .offForSite: return "slider.horizontal.3"
        }
    }

    /// The count in bold, the rest of the sentence regular.
    var title: Text {
        switch self {
        case .blocked(let count):
            let format = String(localized: count == 1 ? "blocking.card.blocked.one" : "blocking.card.blocked.other")
            let parts = format.components(separatedBy: "%d")
            guard parts.count == 2 else { return Text(String(format: format, count)) }
            return Text(parts[0]) + Text("\(count)").bold() + Text(parts[1])
        case .showingOriginal:
            return Text("blocking.card.original")
        case .offForSite(let site):
            return Text(String(format: String(localized: "blocking.card.off_for_site"), site))
        case .hidden:
            return Text(verbatim: "")
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .blocked, .hidden: return "blocking.card.restore"
        case .showingOriginal: return "blocking.card.block_again"
        case .offForSite: return "blocking.card.open_site_settings"
        }
    }
}

/// How many files are arriving, in the menu's Downloads row. Its own view,
/// so the open menu doesn't redraw for each download's progress.
private struct ActiveDownloadCount: View {
    @State private var downloads = BrowserDownloads.shared
    @State private var manager = DownloadManager.shared

    var body: some View {
        let count = downloads.activeCount + manager.activeCount
        if count > 0 {
            Text(verbatim: "\(count)")
                .zenFont(13, weight: .semibold, design: .rounded)
                .foregroundStyle(Color.primary.opacity(0.6))
                .monospacedDigit()
        }
    }
}

/// The ☰ menu's card of extension buttons: one row per loaded extension
/// with a button (`action` in its manifest), its badge on the right. A tap
/// opens its popup or runs it on this page. Nothing shows before iOS 18.4.
private struct WebExtensionMenuRows: View {
    let model: MiniBrowserModel
    let scheme: ColorScheme
    let collapse: () -> Void

    var body: some View {
        if #available(iOS 18.4, *) {
            rows(WebExtensionHost.shared)
        }
    }

    @available(iOS 18.4, *)
    @ViewBuilder
    private func rows(_ host: WebExtensionHost) -> some View {
        let items = host.menuItems(for: model)
        if !items.isEmpty {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 0.5)
                            .padding(.leading, 36)
                    }
                    Button {
                        collapse()
                        // After the menu has folded away, so a popup sheet
                        // isn't presented over a closing menu.
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            host.performAction(item.id, on: model)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Group {
                                if let icon = item.icon {
                                    Image(uiImage: icon)
                                        .resizable()
                                        .scaledToFit()
                                } else {
                                    Image(systemName: "puzzlepiece.extension")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Color.primary)
                                }
                            }
                            .frame(width: 24, height: 24)
                            // The row's text names it; the icon adds nothing to read.
                            .accessibilityHidden(true)
                            Text(verbatim: item.title)
                                .zenFont(16, weight: .medium, design: .rounded)
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if !item.badge.isEmpty {
                                Text(verbatim: item.badge)
                                    .zenFont(12, weight: .semibold, design: .rounded)
                                    .foregroundStyle(Color.primary.opacity(0.7))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.1)))
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(CardPressStyle())
                    .disabled(!item.isEnabled)
                }
            }
            .padding(.horizontal, 14)
            .liftCard(scheme)
        }
    }
}
