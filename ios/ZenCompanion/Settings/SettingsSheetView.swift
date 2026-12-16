import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Settings sheet

/// The settings screen. Rows are grouped and change in place, except the
/// Browser group: its three rows (Search, Pages & tabs, Privacy & blocking)
/// each lead to a subpage, so the browser's many options stay one tap away
/// without crowding the main screen. The account and the "Save shared link
/// as" choice sit on their own above the groups.
struct SettingsSheet: View {
    let account: AccountSnapshot?
    let loadError: String?
    let scheme: ColorScheme
    var normalTabsCapability: NormalTabsCapability = .absent
    /// Called right after the user picks a toolbar placement, so the screen
    /// behind the sheet re-renders immediately instead of on dismissal.
    var onToolbarPlacementChange: (ToolbarPlacement) -> Void = { _ in }
    /// Same for the essentials-per-row choice, which the start-page grid reads.
    var onEssentialsColumnsChange: (EssentialsColumns) -> Void = { _ in }
    /// Starts the Mozilla sign-in from the signed-out account row.
    var onSignIn: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = SettingsModel()
    @State private var isShowingSignOutConfirm: Bool = false
    @State private var isShowingWhatsNew: Bool = false
    @State private var isShowingAutofill = false
    @State private var query = ""
    /// The page a search result opens.
    @State private var searchTarget: SettingsSearchItem?
    /// A row on this page a search result lights up.
    @State private var homeHighlight: String?
    /// Remembered by `LoginStore`, so opening Settings reads no Keychain.
    @AppStorage(LoginStore.toMoveCountKey) private var loginsToMove = 0

    private var access: SettingsAccess {
        SettingsAccess(isSignedIn: account != nil)
    }

    private var appVersionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return String(localized: "Version \(version) (\(build))")
    }

    /// The picker never shows a choice the capability forbids: a stored
    /// `.normal` reads as `.pinned` until normal tabs are supported again.
    private var displayedSaveKind: SaveKind {
        normalTabsCapability == .enabled ? model.saveKind : .pinned
    }

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 20) {
                        if query.isEmpty {
                            accountCard
                            saveKindCard
                            LanguageSettingsSection(scheme: scheme)
                            browserSection
                            layoutSection(model: model)
                            feedbackSection
                            aboutSection
                            footer
                        } else {
                            SettingsSearchResults(query: query, scheme: scheme) { item in
                                openResult(item)
                            }
                        }
                    }
                    .environment(\.settingsHighlight, homeHighlight)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 28)
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search settings"))
                .task(id: homeHighlight) {
                    guard let anchor = homeHighlight else { return }
                    // Once the search bar has closed and the sections are back.
                    try? await Task.sleep(for: .milliseconds(350))
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(anchor, anchor: .center) }
                    try? await Task.sleep(for: .seconds(3))
                    // Free to light the same row again.
                    homeHighlight = nil
                }
                .background(IrisBackground(sheet: true).ignoresSafeArea())
                .navigationTitle(Text("Settings"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        ToolbarIconButton(systemName: "xmark", accessibilityKey: "common.done") {
                            dismiss()
                        }
                    }
                }
                .confirmationDialog(
                    LocalizedStringKey(account?.isDemo == true ? "demo.exit" : "home.sign_out"),
                    isPresented: $isShowingSignOutConfirm,
                    titleVisibility: .visible
                ) {
                    Button(LocalizedStringKey(account?.isDemo == true ? "demo.exit" : "home.sign_out"), role: .destructive) {
                        dismiss()
                        model.signOut()
                    }
                    Button("common.cancel", role: .cancel) {}
                }
                .navigationDestination(isPresented: $isShowingAutofill) {
                    AutofillSettingsPage(scheme: scheme)
                }
                .navigationDestination(item: $searchTarget) { item in
                    page(item.page)
                        .environment(\.settingsHighlight, item.anchor)
                }
                .sheet(isPresented: $isShowingWhatsNew) {
                    WhatsNewSheet(release: WhatsNewRelease.latest, scheme: scheme)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
            }
        }
    }

    // MARK: Search

    private func openResult(_ item: SettingsSearchItem) {
        query = ""
        if item.page == .home {
            homeHighlight = item.anchor
            return
        }
        // As the Autofill row does: if iOS asks for Face ID, the page opens
        // after it.
        if item.page == .autofill { LoginStore.loadBoth() }
        searchTarget = item
    }

    @ViewBuilder
    private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .home: EmptyView()
        case .search: SearchSettingsPage(model: model, scheme: scheme)
        case .pagesTabs: PagesSettingsPage(model: model, scheme: scheme)
        case .appearance: AppearanceSettingsPage(scheme: scheme)
        case .privacy: PrivacySettingsPage(scheme: scheme)
        case .security: ZBrowserCodeSettingsPage(scheme: scheme)
        case .autofill: AutofillSettingsPage(scheme: scheme)
        case .browsingData: BrowsingDataSettingsPage(scheme: scheme)
        case .vpn: BrowserVPNSettingsPage(scheme: scheme)
        case .translation: TranslationSettingsPage(scheme: scheme)
        case .downloads: DownloadsSettingsPage(scheme: scheme)
        case .extensions: WebExtensionSettingsPage(scheme: scheme)
        case .userscripts: UserScriptSettingsPage(scheme: scheme)
        case .raindrop: RaindropSettingsPage(scheme: scheme)
        case .backup: BackupSettingsPage(scheme: scheme)
        }
    }

    // MARK: Account

    /// Email and demo caption on a lift card.
    private func accountBadge(_ account: AccountSnapshot) -> some View {
        HStack(spacing: 12) {
            if Palette.theme.isClassic {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
            } else {
                Text(verbatim: account.isDemo ? "D" : String(account.email.prefix(1)).uppercased())
                    .zenFont(15, weight: .bold, design: .rounded)
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Palette.ctaFill(scheme), in: Circle())
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(account.isDemo ? String(localized: "demo.account_name") : account.email)
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                if account.isDemo {
                    Text("demo.account_caption")
                        .zenFont(12, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                } else if !Palette.theme.isClassic {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Palette.accent(scheme))
                            .frame(width: 6, height: 6)
                        Text("Zen Sync · Connected")
                            .zenFont(12, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
        .liftCard(scheme)
    }

    /// Signed out the account card is one row that starts the existing Mozilla
    /// sign-in flow, where the email and sign-out would be.
    private var signInCard: some View {
        Button {
            // The settings sheet has to be gone before the sign-in sheet can
            // come up: one sheet at a time from the same screen.
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                onSignIn()
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))

                Text("home.sign_in")
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 8)

                SettingsChevron(scheme: scheme)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedButtonStyle())
        .liftCard(scheme)
    }

    /// The destructive action, square on its own card.
    private func signOutButton(_ account: AccountSnapshot) -> some View {
        Button(role: .destructive) {
            isShowingSignOutConfirm = true
        } label: {
            Image(systemName: "rectangle.portrait.and.arrow.right")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(Color.red)
                .offset(x: 2.5) // balances the asymmetric glyph
                .frame(width: 44)
                // As tall as the account card beside it, however many lines
                // the card shows.
                .frame(minHeight: 54, maxHeight: .infinity)
                .modifier(DomedFill(shape: RoundedRectangle(cornerRadius: Palette.liftCornerRadius, style: .continuous), scheme: scheme, fill: Color.red.opacity(scheme == .dark ? 0.15 : 0.08)))
                .glassRim(cornerRadius: Palette.liftCornerRadius)
        }
        .buttonStyle(LiquidPressButtonStyle())
        .accessibilityLabel(Text(account.isDemo ? "demo.exit" : "home.sign_out"))
    }

    /// Email on the left, the destructive action as a compact card beside it.
    /// Signed out both make way for the sign-in row.
    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let account {
                // Accessibility sizes give the badge the full width and move
                // sign-out below it; every other size keeps them side by side.
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        accountBadge(account)
                        signOutButton(account)
                    }
                } else {
                    HStack(spacing: 10) {
                        accountBadge(account)
                        signOutButton(account)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                signInCard
            }
            if let loadError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)

                    Text(loadError)
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.75))
                        .lineSpacing(2)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.orange.opacity(scheme == .dark ? 0.12 : 0.08),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
        }
    }

    // MARK: Save shared link

    @ViewBuilder
    private var saveKindCard: some View {
        if access.showsSaveKind, normalTabsCapability != .absent {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    SettingsRow(title: "settings.save_kind", systemImage: "pin", scheme: scheme) {
                        Menu {
                            ForEach(SaveKind.allCases) { kind in
                                Button {
                                    model.saveKind = kind
                                } label: {
                                    if displayedSaveKind == kind {
                                        Label(kind.title, systemImage: "checkmark")
                                    } else {
                                        Text(kind.title)
                                    }
                                }
                                .disabled(kind == .normal && normalTabsCapability != .enabled)
                            }
                        } label: {
                            SettingsMenuValue(text: displayedSaveKind.title, scheme: scheme)
                        }
                    }
                    .settingsAnchor("save_kind")
                }
                .liftCard(scheme)

                if normalTabsCapability == .disabled {
                    Text("settings.save_kind.normal_disabled_caption")
                        .zenFont(12, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                        .padding(.horizontal, 4)
                }
            }
        }
    }

    // MARK: Browser

    /// The browser's pages in four groups, each row opening its own page.
    /// No values on the right, apart from a short status: the choices are
    /// made on the page, not previewed here.
    @ViewBuilder
    private var browserSection: some View {
        generalSection
        privacySection
        toolsSection
        syncSection
    }

    private var generalSection: some View {
        SettingsSection(title: "General", scheme: scheme) {
            VStack(spacing: 0) {
                NavigationLink {
                    SearchSettingsPage(model: model, scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "settings.search",
                        systemImage: "magnifyingglass",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    PagesSettingsPage(model: model, scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "settings.pages_tabs",
                        systemImage: "bookmark",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    AppearanceSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Appearance",
                        systemImage: "paintbrush",
                        scheme: scheme
                    ) {
                        HStack(spacing: 8) {
                            Text(verbatim: Palette.theme.title)
                                .zenFont(15, design: .rounded)
                                .foregroundStyle(Palette.theme.isClassic ? Palette.ink(scheme).opacity(0.5) : Palette.accent(scheme))
                                .lineLimit(1)
                            SettingsChevron(scheme: scheme)
                        }
                    }
                }
                .buttonStyle(PressedButtonStyle())
            }
            .liftCard(scheme)
        }
    }

    private var privacySection: some View {
        SettingsSection(title: "Privacy & security", scheme: scheme) {
            VStack(spacing: 0) {
                NavigationLink {
                    PrivacySettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "settings.privacy_blocking",
                        systemImage: "shield.lefthalf.filled",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    ZBrowserCodeSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Security",
                        systemImage: "lock.rectangle",
                        scheme: scheme,
                        subtitle: ZBrowserCode.shared.isSet ? "Iris code on" : nil
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                Button {
                    // Both lists are read before the page opens: if iOS asks
                    // for Face ID, the page opens after, instead of the tap
                    // being lost to the prompt.
                    LoginStore.loadBoth()
                    isShowingAutofill = true
                } label: {
                    SettingsRow(
                        title: "Autofill",
                        systemImage: "person.badge.key",
                        scheme: scheme,
                        subtitle: loginsToMove == 0
                            ? nil
                            : "\(loginsToMove) logins to move"
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    BrowsingDataSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Browsing data",
                        systemImage: "clock.arrow.circlepath",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    BrowserVPNSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Browser VPN",
                        systemImage: "lock.shield",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())
            }
            .liftCard(scheme)
        }
    }

    private var toolsSection: some View {
        SettingsSection(title: "Tools", scheme: scheme) {
            VStack(spacing: 0) {
                NavigationLink {
                    TranslationSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Translation",
                        systemImage: "translate",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    DownloadsSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Downloads",
                        systemImage: "arrow.down.circle",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    WebExtensionSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Extensions",
                        systemImage: "puzzlepiece.extension",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    UserScriptSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Userscripts",
                        systemImage: "curlybraces",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())
            }
            .liftCard(scheme)
        }
    }

    private var syncSection: some View {
        SettingsSection(title: "Sync & backup", scheme: scheme) {
            VStack(spacing: 0) {
                NavigationLink {
                    RaindropSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Raindrop",
                        systemImage: "cloud",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                NavigationLink {
                    BackupSettingsPage(scheme: scheme)
                } label: {
                    SettingsRow(
                        title: "Backup",
                        systemImage: "externaldrive",
                        scheme: scheme
                    ) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())
            }
            .liftCard(scheme)
        }
    }

    // MARK: Layout

    private func layoutSection(model: SettingsModel) -> some View {
        SettingsSection(title: "Layout", scheme: scheme) {
            VStack(spacing: 0) {
                if access.showsEssentialsColumns {
                    SettingsRow(title: "settings.essentials_columns", systemImage: "rectangle.grid.3x2", scheme: scheme) {
                        Menu {
                            ForEach(EssentialsColumns.allCases) { columns in
                                Button {
                                    model.essentialsColumns = columns
                                    onEssentialsColumnsChange(columns)
                                } label: {
                                    if model.essentialsColumns == columns {
                                        Label(columns.title, systemImage: "checkmark")
                                    } else {
                                        Text(columns.title)
                                    }
                                }
                            }
                        } label: {
                            SettingsMenuValue(text: model.essentialsColumns.title, scheme: scheme)
                        }
                    }
                    .settingsAnchor("essentials_columns")

                    SettingsHairline(scheme: scheme)
                }

                SettingsRow(title: "settings.toolbar", systemImage: "arrow.up.and.down", scheme: scheme) {
                    Menu {
                        ForEach(ToolbarPlacement.allCases) { placement in
                            Button {
                                model.toolbarPlacement = placement
                                onToolbarPlacementChange(placement)
                            } label: {
                                if model.toolbarPlacement == placement {
                                    Label(placement.title, systemImage: "checkmark")
                                } else {
                                    Text(placement.title)
                                }
                            }
                        }
                    } label: {
                        SettingsMenuValue(text: model.toolbarPlacement.title, scheme: scheme)
                    }
                }
                .settingsAnchor("toolbar")
            }
            .liftCard(scheme)
        }
    }

    // MARK: Feedback

    private var feedbackSection: some View {
        SettingsSection(title: "Feedback", scheme: scheme) {
            VStack(spacing: 0) {
                Link(destination: Legal.feedbackURL) {
                    SettingsRow(title: "legal.feedback", systemImage: "bubble.left.and.text.bubble.right", scheme: scheme) {
                        SettingsExternalMark(scheme: scheme)
                    }
                    .settingsAnchor("feedback")
                }
            }
            .liftCard(scheme)
        }
    }

    // MARK: About

    private var aboutSection: some View {
        SettingsSection(title: "About", scheme: scheme) {
            VStack(spacing: 0) {
                Button {
                    isShowingWhatsNew = true
                } label: {
                    SettingsRow(title: "settings.whats_new", systemImage: "sparkles", scheme: scheme) {
                        SettingsChevron(scheme: scheme)
                    }
                    .settingsAnchor("whats_new")
                }
                .buttonStyle(PressedButtonStyle())

                SettingsHairline(scheme: scheme)

                Link(destination: Legal.publicPolicyURL) {
                    SettingsRow(title: "legal.privacy", systemImage: "hand.raised", scheme: scheme) {
                        SettingsExternalMark(scheme: scheme)
                    }
                    .settingsAnchor("privacy_policy")
                }

                SettingsHairline(scheme: scheme)

                SettingsRow(title: "app.name", systemImage: "info.circle", scheme: scheme) {
                    Text(appVersionString)
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.4))
                }
            }
            .liftCard(scheme)
        }
    }

    // MARK: Footer

    /// Disclaimer and icon attribution. The disclaimer leads: it is the legal
    /// notice, so it sits above the attribution and reads one step larger.
    private var footer: some View {
        VStack(spacing: 6) {
            Text("home.disclaimer")
                .zenFont(13, weight: .regular, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.4))

            Text("home.license_attribution")
                .zenFont(11, weight: .regular, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.35))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }
}

// MARK: - Browser subpages

/// The shared frame of a Browser subpage: a scrolling column of cards on the
/// sheet background, titled in the navigation bar.
struct SettingsSubpage<Content: View>: View {
    let title: LocalizedStringKey
    let scheme: ColorScheme
    @ViewBuilder var content: Content

    /// The row a search result opened this page for.
    @Environment(\.settingsHighlight) private var highlight

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    content
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .background(IrisBackground(sheet: true).ignoresSafeArea())
            .navigationTitle(Text(title))
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard let highlight else { return }
                // Once the push has settled.
                try? await Task.sleep(for: .milliseconds(300))
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(highlight, anchor: .center) }
            }
        }
    }
}

/// Search: the engine list with the custom engines in it, adding a new one,
/// and whether the app opens straight into a search tab.
private struct SearchSettingsPage: View {
    @Bindable var model: SettingsModel
    let scheme: ColorScheme

    var body: some View {
        SettingsSubpage(title: "settings.search", scheme: scheme) {
            SettingsSection(title: "settings.search_engine", scheme: scheme) {
                VStack(spacing: 0) {
                    ForEach(model.availableSearchEngines) { engine in
                        engineRow(engine)
                        SettingsHairline(scheme: scheme)
                    }

                    NavigationLink {
                        AddSearchEngineView(model: model, scheme: scheme)
                    } label: {
                        SettingsRow(
                            title: "settings.search_engine.add",
                            systemImage: "plus",
                            scheme: scheme,
                            color: Palette.coral(scheme)
                        ) {
                            EmptyView()
                        }
                        .settingsAnchor("add_search_engine")
                    }
                    .buttonStyle(PressedButtonStyle())
                }
                .liftCard(scheme)
            }
            .settingsAnchor("search_engine")

            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "settings.open_into_search",
                    systemImage: "keyboard",
                    scheme: scheme,
                    subtitle: "settings.open_into_search.subtitle",
                    isOn: $model.openIntoSearch
                )
                .settingsAnchor("open_into_search")
            }
            .liftCard(scheme)
        }
    }

    /// Tapping the row picks the engine. Custom engines carry a delete button.
    private func engineRow(_ engine: SearchEngine) -> some View {
        let isSelected = model.selectedSearchEngine.id == engine.id
        let isCustom = model.customSearchEngines.contains { $0.id == engine.id }
        return HStack(spacing: 12) {
            Button {
                model.selectedSearchEngine = engine
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.coral(scheme))
                        .frame(width: 20)
                        .opacity(isSelected ? 1 : 0)
                    Text(engine.displayName)
                        .zenFont(16, weight: .medium, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme))
                    Spacer(minLength: 8)
                }
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressedButtonStyle())
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if isCustom {
                Button(role: .destructive) {
                    model.deleteCustomSearchEngine(engine)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.red.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LiquidPressButtonStyle())
                .accessibilityLabel(Text("Delete"))
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, isCustom ? 6 : 16)
    }
}

/// Pages & tabs: which pages survive, how long kept pages live, and whether
/// tabs open in the default browser instead of the built-in one.
private struct PagesSettingsPage: View {
    @Bindable var model: SettingsModel
    let scheme: ColorScheme

    var body: some View {
        SettingsSubpage(title: "settings.pages_tabs", scheme: scheme) {
            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "settings.keep_only_chosen",
                    systemImage: "bookmark",
                    scheme: scheme,
                    subtitle: "settings.keep_only_chosen.subtitle",
                    isOn: $model.keepOnlyChosenPages
                )
                .settingsAnchor("keep_only_chosen")

                SettingsHairline(scheme: scheme)

                SettingsRow(title: "settings.kept_lifetime", systemImage: "clock", scheme: scheme) {
                    Menu {
                        ForEach(KeptPageLifetime.allCases) { lifetime in
                            Button {
                                model.keptPageLifetime = lifetime
                            } label: {
                                if model.keptPageLifetime == lifetime {
                                    Label(lifetime.title, systemImage: "checkmark")
                                } else {
                                    Text(lifetime.title)
                                }
                            }
                        }
                    } label: {
                        SettingsMenuValue(text: model.keptPageLifetime.title, scheme: scheme)
                    }
                }
                .settingsAnchor("kept_lifetime")
            }
            .liftCard(scheme)

            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "settings.external_browser",
                    systemImage: "safari",
                    scheme: scheme,
                    isOn: $model.alwaysOpenExternally
                )
                .settingsAnchor("external_browser")
            }
            .liftCard(scheme)

            VStack(alignment: .leading, spacing: 6) {
                SettingsRow(title: "Keep pages open", systemImage: "moon.zzz", scheme: scheme) {
                    Menu {
                        ForEach(BackgroundKeepAlive.choices, id: \.self) { minutes in
                            Button {
                                keepPagesOpenMinutes = minutes
                            } label: {
                                if keepPagesOpenMinutes == minutes {
                                    Label(Self.keepOpenTitle(minutes), systemImage: "checkmark")
                                } else {
                                    Text(Self.keepOpenTitle(minutes))
                                }
                            }
                        }
                    } label: {
                        SettingsMenuValue(text: Self.keepOpenTitle(keepPagesOpenMinutes), scheme: scheme)
                    }
                }
                .settingsAnchor("keep_pages_open")
                .liftCard(scheme)

                Text("After you leave Iris, the open page stays as it was for this long, instead of loading again when you come back. Uses a little battery meanwhile.")
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                    .padding(.horizontal, 4)
            }

            SettingsSection(title: "Private tabs", scheme: scheme) {
                // Their lock is under Security, with the Z-Browser code.
                SettingsToggleRow(
                    title: "Keep private tabs",
                    systemImage: "eye.slash",
                    scheme: scheme,
                    subtitle: "Their data is still wiped: they reload signed out",
                    isOn: $privateTabs.keepTabs
                )
                .settingsAnchor("keep_private_tabs")
                .liftCard(scheme)
            }
        }
    }

    @Bindable private var privateTabs = PrivateTabsSettings.shared
    @AppStorage(BackgroundKeepAlive.minutesKey) private var keepPagesOpenMinutes = BackgroundKeepAlive.defaultMinutes

    private static func keepOpenTitle(_ minutes: Int) -> String {
        switch minutes {
        case 0: return String(localized: "Off")
        case 60: return String(localized: "1 hour")
        default: return String(localized: "\(minutes) minutes")
        }
    }
}

/// Appearance: how a page looks on screen.
private struct AppearanceSettingsPage: View {
    let scheme: ColorScheme
    @AppStorage(SidewaysPageEdges.key) private var pageBehindIsland = SidewaysPageEdges.defaultBehindIsland

    var body: some View {
        SettingsSubpage(title: "Appearance", scheme: scheme) {
            SettingsSection(title: "Theme", scheme: scheme) {
                ThemePicker()
            }
            .settingsAnchor("theme")
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleRow(
                    title: "Page behind the Dynamic Island",
                    systemImage: "iphone.landscape",
                    scheme: scheme,
                    subtitle: "Landscape only",
                    isOn: $pageBehindIsland
                )
                .settingsAnchor("page_behind_island")
                .liftCard(scheme)

                Text("Landscape only: with iPhone sideways, the page fills the whole screen. Turned off, it stops beside the Dynamic Island, and the strips at the sides take the page's own background. Upright, nothing changes.")
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// Privacy & blocking: the three blocking switches for every site, and
/// clearing what websites stored.
private struct PrivacySettingsPage: View {
    let scheme: ColorScheme

    @State private var isShowingClearWebsiteData = false
    @AppStorage(FingerprintShield.extraNoiseKey) private var addsFingerprintNoise = false
    @AppStorage(FingerprintShield.privacySignalsKey) private var sendsPrivacySignals = false

    var body: some View {
        SettingsSubpage(title: "settings.privacy_blocking", scheme: scheme) {
            ContentBlockingSettingsView(scheme: scheme)
            .settingsAnchor("content_blocking")

            SettingsSection(title: "Fingerprinting", scheme: scheme) {
                SettingsToggleRow(
                    title: "Extra fingerprint noise",
                    systemImage: "waveform.path",
                    scheme: scheme,
                    subtitle: "A second layer on top of the one iOS gives every tab.",
                    isOn: $addsFingerprintNoise
                )
                .settingsAnchor("extra_noise")
                .liftCard(scheme)

                note("When on, Iris changes a few pixels in canvas drawings and WebGL images, and audio samples by a millionth, before a page reads them. You can\u{2019}t see or hear it, but the fingerprints pages make from them change on every site and at every launch. It takes effect on the next page you open.")

                note("Most people don\u{2019}t need it: iOS already scrambles these fingerprints for each site, in normal and private tabs. Turn it on for a backup in case a site gets around Apple\u{2019}s protection, or a future iOS changes it. Leave it off if photo editors, drawing pages or \u{201C}are you human\u{201D} checks misbehave, or if you want Iris to look just like Safari: a careful page can sometimes tell these functions were changed, and that alone makes you stand out.")

                SettingsToggleRow(
                    title: "Privacy signals",
                    systemImage: "hand.raised",
                    scheme: scheme,
                    subtitle: "Do Not Track, Global Privacy Control and a common core count.",
                    isOn: $sendsPrivacySignals
                )
                .settingsAnchor("privacy_signals")
                .liftCard(scheme)

                note("When on, pages that check see Do Not Track and Global Privacy Control turned on, asking them not to track or sell your data, and see 4 processor cores instead of your iPhone\u{2019}s real count. Sites are free to ignore the requests, though GPC is a legal opt-out of data sales in some places (such as California). Pages only see them in their scripts: iOS doesn\u{2019}t let browsers add them to every request. It takes effect on the next page you open.")

                note("Off by default because they make you stand out. Safari sends neither signal, so the few browsers that do are easier to pick out of the crowd, and fingerprinting is about exactly that: what sets you apart. Privacy test sites score these as wins, but blending in with every other iPhone protects you more than asking politely. Turn them on if you\u{2019}d rather state your choice than blend in.")
            }

            SettingsSection(title: "settings.website_data", scheme: scheme) {
                VStack(spacing: 0) {
                    Button {
                        isShowingClearWebsiteData = true
                    } label: {
                        SettingsRow(
                            title: "settings.clear_website_data",
                            systemImage: "trash",
                            scheme: scheme,
                            color: .red
                        ) {
                            EmptyView()
                        }
                        .settingsAnchor("clear_website_data")
                    }
                    .buttonStyle(PressedButtonStyle())
                }
                .liftCard(scheme)
            }
        }
        .confirmationDialog(
            "settings.clear_website_data",
            isPresented: $isShowingClearWebsiteData,
            titleVisibility: .visible
        ) {
            Button("settings.clear_website_data", role: .destructive) {
                BrowserWebsiteData.clearAll()
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("settings.clear_website_data.message")
        }
    }

    /// The small grey text under a switch.
    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .zenFont(13, design: .rounded)
            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

/// Browsing data: the history, and clearing what the browser keeps, by time
/// range and by kind, as in Firefox.
private struct BrowsingDataSettingsPage: View {
    let scheme: ColorScheme

    @State private var range: BrowsingDataRange = .lastHour
    @State private var kinds: BrowsingDataKinds = .standard
    @State private var isConfirming = false
    @State private var isClearing = false
    @State private var cleared = false
    @State private var isForgettingSignIns = false
    private var history: BrowserHistoryStore { .shared }
    private var privateSignIns: PrivateSignIns { .shared }

    var body: some View {
        SettingsSubpage(title: "Browsing data", scheme: scheme) {
            SettingsSection(title: "history.title", scheme: scheme) {
                NavigationLink {
                    BrowserHistoryView(onOpen: nil, embedded: true)
                } label: {
                    SettingsRow(
                        title: "history.title",
                        systemImage: "clock.arrow.circlepath",
                        scheme: scheme
                    ) {
                        HStack(spacing: 8) {
                            Text(verbatim: history.visits.count.formatted())
                                .zenFont(15, design: .rounded)
                                .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                            SettingsChevron(scheme: scheme)
                        }
                    }
                    .settingsAnchor("history")
                }
                .buttonStyle(PressedButtonStyle())
                .liftCard(scheme)
            }

            SettingsSection(title: "Clear browsing data", scheme: scheme) {
                VStack(spacing: 0) {
                    SettingsRow(title: "Time range", systemImage: "calendar", scheme: scheme) {
                        Menu {
                            ForEach(BrowsingDataRange.allCases) { option in
                                Button {
                                    range = option
                                } label: {
                                    if range == option {
                                        Label(option.title, systemImage: "checkmark")
                                    } else {
                                        Text(option.title)
                                    }
                                }
                            }
                        } label: {
                            SettingsMenuValue(text: range.title, scheme: scheme)
                        }
                    }
                    SettingsHairline(scheme: scheme)
                    kindToggle(.history, title: "history.title", systemImage: "clock", subtitle: "Pages you visited")
                    SettingsHairline(scheme: scheme)
                    kindToggle(.siteData, title: "Cookies and site data", systemImage: "person.badge.key",
                               subtitle: "Signs you out of most sites")
                    SettingsHairline(scheme: scheme)
                    kindToggle(.cache, title: "Cached files", systemImage: "internaldrive",
                               subtitle: "Pages and images kept to load faster")
                    SettingsHairline(scheme: scheme)
                    kindToggle(.permissions, title: "Site permissions", systemImage: "hand.raised",
                               subtitle: "Camera, microphone, location answers; all of them")
                }
                .liftCard(scheme)

                Button {
                    isConfirming = true
                } label: {
                    SettingsRow(
                        title: cleared ? "Cleared" : "Clear data",
                        systemImage: cleared ? "checkmark" : "trash",
                        scheme: scheme,
                        color: cleared ? nil : .red
                    ) {
                        if isClearing { ProgressView().controlSize(.small) }
                    }
                }
                .buttonStyle(PressedButtonStyle())
                .disabled(kinds.isEmpty || isClearing)
                .liftCard(scheme)

                Text("Passkeys and passwords saved in Iris are under Autofill; others live in the iOS Passwords app. Private tabs keep nothing once they close, but the sign-ins you choose to keep.")
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                    .padding(.horizontal, 4)
            }
            .settingsAnchor("clear_browsing_data")

            SettingsSection(title: "Private tabs", scheme: scheme) {
                Button {
                    isForgettingSignIns = true
                } label: {
                    SettingsRow(
                        title: "Forget private sign-ins",
                        systemImage: "person.badge.key",
                        scheme: scheme,
                        color: privateSignIns.sites.isEmpty ? nil : .red
                    ) {
                        Text(verbatim: privateSignIns.sites.count.formatted())
                            .zenFont(15, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                    }
                    .settingsAnchor("forget_private_signins")
                }
                .buttonStyle(PressedButtonStyle())
                .disabled(privateSignIns.sites.isEmpty)
                .liftCard(scheme)

                Text("Sites where you turned on Stay signed in, from a private tab's menu. Their sign-ins stay on this iPhone only, never in a backup.")
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                    .padding(.horizontal, 4)
            }
        }
        .onChange(of: range) { _, _ in cleared = false }
        .onChange(of: kinds) { _, _ in cleared = false }
        .confirmationDialog(
            Text(verbatim: String(localized: "Clear browsing data") + ": " + range.title),
            isPresented: $isConfirming,
            titleVisibility: .visible
        ) {
            Button("Clear data", role: .destructive) {
                isClearing = true
                Task {
                    await BrowsingData.clear(kinds, range: range)
                    isClearing = false
                    cleared = true
                }
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
        .confirmationDialog(
            Text("Forget private sign-ins"),
            isPresented: $isForgettingSignIns,
            titleVisibility: .visible
        ) {
            Button("Forget", role: .destructive) {
                privateSignIns.forgetAll()
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("Private tabs open signed out again. Tabs open now stay signed in until they close.")
        }
    }

    private func kindToggle(
        _ kind: BrowsingDataKinds,
        title: LocalizedStringKey,
        systemImage: String,
        subtitle: LocalizedStringKey
    ) -> some View {
        SettingsToggleRow(
            title: title,
            systemImage: systemImage,
            scheme: scheme,
            subtitle: subtitle,
            isOn: Binding(
                get: { kinds.contains(kind) },
                set: { on in
                    if on { kinds.insert(kind) } else { kinds.remove(kind) }
                }
            )
        )
    }
}

/// Backups: export and import by hand, and automatic ones into a folder.
/// With a backup password, sign-ins, VPN, cookies, history and private tabs
/// go in too, locked with it.
private struct BackupSettingsPage: View {
    let scheme: ColorScheme

    @Bindable private var backup = BrowserBackup.shared
    @State private var message: String?
    @State private var pending: BackupFile?
    @State private var unlockPassword = ""
    @State private var restoring = false
    @State private var restored = false
    @State private var settingPassword = false
    @State private var newPassword = ""
    @State private var confirmPassword = ""

    var body: some View {
        SettingsSubpage(title: "Backup", scheme: scheme) {
            VStack(spacing: 0) {
                Button {
                    message = nil
                    backup.export { message = $0 }
                } label: {
                    SettingsRow(title: "Export a backup", systemImage: "square.and.arrow.up", scheme: scheme) { EmptyView() }
                    .settingsAnchor("export_backup")
                }
                .buttonStyle(PressedButtonStyle())
                SettingsHairline(scheme: scheme)
                Button {
                    message = nil
                    backup.pickBackup { result in
                        switch result {
                        case .success(let file):
                            unlockPassword = ""
                            pending = file
                        case .failure(let error): message = error.localizedDescription
                        case nil: break
                        }
                    }
                } label: {
                    SettingsRow(
                        title: restoring ? "Restoring\u{2026}" : "Import a backup",
                        systemImage: "square.and.arrow.down",
                        scheme: scheme
                    ) { EmptyView() }
                }
                .buttonStyle(PressedButtonStyle())
                .disabled(restoring)
            }
            .liftCard(scheme)

            if let message {
                Text(verbatim: message)
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsSection(title: "Backup password", scheme: scheme) {
                VStack(spacing: 0) {
                    Button {
                        newPassword = ""
                        confirmPassword = ""
                        settingPassword = true
                    } label: {
                        SettingsRow(
                            title: backup.hasPassword ? "Change password" : "Set a password",
                            systemImage: backup.hasPassword ? "lock.fill" : "lock.open",
                            scheme: scheme
                        ) { EmptyView() }
                    }
                    .buttonStyle(PressedButtonStyle())
                    if backup.hasPassword {
                        SettingsHairline(scheme: scheme)
                        Button {
                            Task {
                                guard await backup.setPassword(nil) else { return }
                                message = String(localized: "Password removed. Backups from now on leave out the locked data.")
                            }
                        } label: {
                            SettingsRow(title: "Remove password", systemImage: "lock.slash", scheme: scheme, color: .red) { EmptyView() }
                        }
                        .buttonStyle(PressedButtonStyle())
                    }
                }
                .liftCard(scheme)
            }
            .settingsAnchor("backup_password")

            Text(verbatim: backup.hasPassword
                ? "Backups also hold your sign-ins (Firefox Account, Raindrop), VPN profiles and configs, website logins (cookies), history and kept private tabs, locked with this password. Forget it and a restore still brings back everything else."
                : "Without a password, backups leave out your sign-ins (Firefox Account, Raindrop), VPN profiles and configs, website logins (cookies), history and private tabs. Set one to include them, locked.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)

            SettingsSection(title: "Passkeys and passwords", scheme: scheme) {
                VStack(spacing: 0) {
                    SettingsToggleRow(
                        title: "Include passkeys",
                        systemImage: "person.badge.key",
                        scheme: scheme,
                        subtitle: "Keychain passkeys; Secure Enclave ones can\u{2019}t leave the chip",
                        isOn: $backup.includePasskeys
                    )
                    .settingsAnchor("include_passkeys")
                    SettingsHairline(scheme: scheme)
                    SettingsToggleRow(
                        title: "Include saved logins",
                        systemImage: "key.fill",
                        scheme: scheme,
                        subtitle: "Saved passwords and the logins to move",
                        isOn: $backup.includeLogins
                    )
                    .settingsAnchor("include_logins")
                }
                .liftCard(scheme)
                .disabled(!backup.hasPassword)
                .opacity(backup.hasPassword ? 1 : 0.5)

                Text("Only in backups you export by hand, after Face ID or the passcode, and only with a backup password. Automatic backups run unattended, so they never include them. Saved usernames and contact info go into every backup.")
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsSection(title: "Automatic backup", scheme: scheme) {
                VStack(spacing: 0) {
                    ForEach(BrowserBackup.Frequency.allCases) { frequency in
                        if frequency != .off { SettingsHairline(scheme: scheme) }
                        Button { backup.frequency = frequency } label: {
                            HStack {
                                Text(verbatim: frequency.title)
                                    .zenFont(16, weight: .medium, design: .rounded)
                                    .foregroundStyle(Palette.ink(scheme))
                                Spacer()
                                if backup.frequency == frequency {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Palette.ink(scheme))
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressedButtonStyle())
                    }
                }
                .liftCard(scheme)
            }
            .settingsAnchor("automatic_backup")

            VStack(spacing: 0) {
                Button {
                    backup.chooseFolder { problem in if let problem { message = problem } }
                } label: {
                    SettingsRow(
                        title: LocalizedStringKey(backup.folderName.map { "Folder: \($0)" } ?? "Choose a folder"),
                        systemImage: "folder",
                        scheme: scheme
                    ) { EmptyView() }
                }
                .buttonStyle(PressedButtonStyle())
                if backup.folderName != nil {
                    SettingsHairline(scheme: scheme)
                    Button { backup.backUpNow() } label: {
                        SettingsRow(
                            title: backup.isRunning ? "Backing up\u{2026}" : "Back up now",
                            systemImage: "arrow.clockwise",
                            scheme: scheme
                        ) { EmptyView() }
                    }
                    .buttonStyle(PressedButtonStyle())
                    .disabled(backup.isRunning)
                }
            }
            .liftCard(scheme)

            if let problem = backup.problem {
                Text(verbatim: problem)
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let last = backup.lastBackup {
                Text("Last backup: \(last.formatted(date: .abbreviated, time: .shortened))")
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("A backup holds all your settings, site permissions, userscripts and open tabs. Automatic backups run when Iris opens or comes to the front and the last one is older than the interval. The folder keeps the newest \(BrowserBackup.keptBackups).")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Backup password", isPresented: $settingPassword) {
            SecureField("Password", text: $newPassword)
            SecureField("Same password again", text: $confirmPassword)
            Button("Save") { savePassword() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("At least 8 characters. Keep it somewhere safe: without it, the locked part of a backup can\u{2019}t be opened.")
        }
        .alert(
            "Restore this backup?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { file in
            if file.vault != nil {
                SecureField("Backup password", text: $unlockPassword)
                Button("Restore everything") { restore(file, password: unlockPassword) }
                Button("Restore without locked data") { restore(file, password: nil) }
            } else {
                Button("Restore", role: .destructive) { restore(file, password: nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { file in
            Text(verbatim: Self.summary(of: file))
        }
        .alert("Backup restored", isPresented: $restored) {
            Button("Close Iris") {
                UserDefaults.standard.synchronize()
                AppGroup.defaults.synchronize()
                exit(0)
            }
        } message: {
            Text("Iris closes now so everything starts with the restored settings. Open it again from the Home Screen.")
        }
    }

    private func savePassword() {
        guard newPassword.count >= BrowserBackup.minimumPasswordLength else {
            message = String(localized: "The password needs at least 8 characters. Nothing was changed.")
            return
        }
        guard newPassword == confirmPassword else {
            message = String(localized: "The two passwords don\u{2019}t match. Nothing was changed.")
            return
        }
        let password = newPassword
        Task {
            guard await backup.setPassword(password) else { return }
            message = String(localized: "Password set. Backups from now on include the locked data.")
        }
    }

    private func restore(_ file: BackupFile, password: String?) {
        pending = nil
        restoring = true
        Task {
            do {
                try await backup.restore(file, password: password)
                restoring = false
                restored = true
            } catch {
                restoring = false
                message = error.localizedDescription
                // Asked again, so a mistyped password is one more try.
                try? await Task.sleep(for: .milliseconds(400))
                unlockPassword = ""
                pending = file
            }
        }
    }

    private static func summary(of file: BackupFile) -> String {
        let date = file.createdAt.formatted(date: .abbreviated, time: .shortened)
        let settingsCount = file.settings.count + file.sharedSettings.count
        let settings = String(localized: "\(settingsCount) settings")
        let tabs = String(localized: "\(file.tabs.count) tabs")
        var text = file.sitePermissions == nil
            ? String(localized: "From \(date): \(settings) and \(tabs).")
            : String(localized: "From \(date): \(settings), site permissions and \(tabs).")
        if let scripts = UserScriptStore.scripts(inBackup: file.userScripts), !scripts.isEmpty {
            let names = scripts.map { $0.metadata.displayName(language: AppLanguage.current) }
                .formatted(.list(type: .and))
            text += "\n\n" + String(localized: "Userscripts: \(names). They come back turned off: look at each one in Settings › Browser › Userscripts before you turn it on.")
        }
        if let items = WebExtensionStore.items(inBackup: file.webExtensions), !items.isEmpty {
            let names = items.map(\.item.name).formatted(.list(type: .and))
            text += "\n\n" + String(localized: "Extensions: \(names). They come back turned off: look at each one in Settings › Browser › Extensions before you turn it on.")
        }
        if file.vault != nil {
            text += "\n\n" + String(localized: "It has a locked part (sign-ins, VPN, website logins, history, private tabs). Enter its password to restore it too.")
        }
        text += "\n\n" + String(localized: "Your current settings are replaced. The tabs are added to the ones open now. Iris closes afterwards; open it again.")
        return text
    }
}

/// Where downloads are saved: Z-Browser's folder, a folder picked in Files,
/// or Apple's save screen each time.
private struct DownloadsSettingsPage: View {
    let scheme: ColorScheme

    @Bindable private var folder = BrowserDownloadFolder.shared
    @Bindable private var manager = DownloadManager.shared
    @State private var picking = false
    @State private var error: String?

    var body: some View {
        SettingsSubpage(title: "Downloads", scheme: scheme) {
            SettingsSection(title: "Save to", scheme: scheme) {
                VStack(spacing: 0) {
                    choiceRow(
                        "\(BrowserDownloadFolder.appFolderName)\u{2019}s folder",
                        subtitle: "On My iPhone \u{203A} \(BrowserDownloadFolder.appFolderName)",
                        systemImage: "iphone",
                        selected: folder.choice == .appFolder
                    ) { folder.choice = .appFolder }
                    SettingsHairline(scheme: scheme)
                    choiceRow(
                        folder.pickedName ?? "A folder you pick",
                        subtitle: folder.pickedName == nil ? "iCloud Drive, On My iPhone, or any app in Files" : "Tap to use it, or Choose another below",
                        systemImage: "folder",
                        selected: folder.choice == .picked
                    ) {
                        if folder.pickedName == nil { picking = true } else { folder.choice = .picked }
                    }
                    SettingsHairline(scheme: scheme)
                    choiceRow(
                        "Ask every time",
                        subtitle: "Apple\u{2019}s save screen for each file",
                        systemImage: "questionmark.folder",
                        selected: folder.choice == .ask
                    ) { folder.choice = .ask }
                }
                .liftCard(scheme)
            }
            .settingsAnchor("download_folder")

            VStack(spacing: 0) {
                Button {
                    error = nil
                    picking = true
                } label: {
                    SettingsRow(
                        title: folder.pickedName == nil ? "Choose a folder" : "Choose another folder",
                        systemImage: "folder.badge.plus",
                        scheme: scheme
                    ) { EmptyView() }
                }
                .buttonStyle(PressedButtonStyle())
            }
            .liftCard(scheme)

            if let message = error ?? (folder.choice == .picked ? folder.problem : nil) {
                Text(verbatim: message)
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("If the folder you picked can\u{2019}t be reached (it was moved, deleted, or its app signed out), files go to \(BrowserDownloadFolder.appFolderName)\u{2019}s folder instead and the download says so. Downloads stay listed in the browser menu \u{203A} Downloads until you remove them.\n\nIf Files\u{2019} Open button does nothing when you choose a folder, iOS doesn\u{2019}t trust how this copy of the app was signed. This happens with sideloaded apps. Re-sign it with your signer\u{2019}s fix for Files access (in FlareStore: \u{201C}Fix Files import (App ID)\u{201D}), then install it again. Until then, Ask every time works: the save screen opens in the folder you used last, so it\u{2019}s one tap on Save.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)

            SettingsSection(title: "Downloader", scheme: scheme) {
                VStack(spacing: 0) {
                    SettingsRow(
                        title: "Downloads at once",
                        systemImage: "square.stack.3d.down.right",
                        scheme: scheme,
                        subtitle: "The rest wait their turn"
                    ) {
                        countStepper($manager.simultaneous, range: 1...6, label: "Downloads at once")
                    }
                    .settingsAnchor("downloads_at_once")
                    SettingsHairline(scheme: scheme)
                    SettingsRow(
                        title: "Connections per file",
                        systemImage: "point.3.connected.trianglepath.dotted",
                        scheme: scheme,
                        subtitle: "More can be faster; some sites limit it"
                    ) {
                        countStepper($manager.connections, range: 1...8, label: "Connections per file")
                    }
                    .settingsAnchor("connections_per_file")
                    SettingsHairline(scheme: scheme)
                    SettingsToggleRow(
                        title: "Retry automatically",
                        systemImage: "arrow.clockwise",
                        scheme: scheme,
                        subtitle: "After a dropped connection or a busy server",
                        isOn: $manager.retriesAutomatically
                    )
                    .settingsAnchor("retry_automatically")
                    SettingsHairline(scheme: scheme)
                    SettingsToggleRow(
                        title: "Find videos on pages",
                        systemImage: "film.stack",
                        scheme: scheme,
                        subtitle: "Lists them in the menu \u{203A} Videos and links",
                        isOn: $manager.findsMedia
                    )
                    .settingsAnchor("find_videos")
                }
                .liftCard(scheme)
            }

            Text("Files from secure (https) sites download in parts at once, pause and resume, and survive a relaunch. Videos made of many small pieces (HLS streams) are joined into one MP4; live streams record until you tap Stop. Videos protected against copying (DRM) can\u{2019}t be saved. Leaving the app pauses downloads after a short while; they resume when you come back.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: picking) { _, now in
            guard now else { return }
            picking = false
            folder.presentPicker { kept in
                if !kept { error = String(localized: "Couldn\u{2019}t keep access to that folder. Try another one.") }
            }
        }
    }

    private func countStepper(_ value: Binding<Int>, range: ClosedRange<Int>, label: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(value.wrappedValue)")
                .zenFont(16, weight: .semibold, design: .rounded)
                .foregroundStyle(Palette.ink(scheme))
                .monospacedDigit()
                .accessibilityHidden(true)
            Stepper(value: value, in: range) {
                Text(verbatim: "\(value.wrappedValue)")
            }
            .labelsHidden()
            .accessibilityLabel(Text(label))
            .accessibilityValue(Text(verbatim: "\(value.wrappedValue)"))
        }
    }

    private func choiceRow(
        _ title: String,
        subtitle: String,
        systemImage: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .zenFont(16, weight: .medium, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme))
                        .lineLimit(1)
                    Text(verbatim: subtitle)
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink(scheme))
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedButtonStyle())
    }
}

/// The browser-only VPN: on/off, its state, and the profiles (each a set of
/// WireGuard servers, tried in order).
private struct BrowserVPNSettingsPage: View {
    let scheme: ColorScheme

    @Bindable private var vpn = BrowserVPN.shared
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        SettingsSubpage(title: "Browser VPN", scheme: scheme) {
            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "Browser VPN",
                    systemImage: "lock.shield",
                    scheme: scheme,
                    subtitle: LocalizedStringKey(statusText),
                    isOn: Binding(get: { vpn.isEnabled }, set: { vpn.isEnabled = $0 })
                )
                .settingsAnchor("vpn_switch")
                .disabled(vpn.servers.isEmpty)
                SettingsHairline(scheme: scheme)
                SettingsToggleRow(
                    title: "Block WebRTC",
                    systemImage: "phone.down",
                    scheme: scheme,
                    subtitle: "Keeps your real IP from pages. Calls in pages won\u{2019}t connect while the VPN is on.",
                    isOn: $vpn.blocksWebRTC
                )
                .settingsAnchor("block_webrtc")
                SettingsHairline(scheme: scheme)
                SettingsToggleRow(
                    title: "Use the server\u{2019}s time zone",
                    systemImage: "clock",
                    scheme: scheme,
                    subtitle: "Pages see the clock of the VPN server\u{2019}s country, so the time matches the address.",
                    isOn: $vpn.followsServerTimeZone
                )
                .settingsAnchor("server_time_zone")
                SettingsHairline(scheme: scheme)
                SettingsToggleRow(
                    title: "Play videos through the VPN",
                    systemImage: "play.rectangle",
                    scheme: scheme,
                    subtitle: "Pages download videos themselves, through the VPN, instead of handing them to iOS\u{2019}s player, which can go around it. AirPlay doesn\u{2019}t work for these videos while the VPN is on.",
                    isOn: $vpn.playsVideoThroughPage
                )
                .settingsAnchor("videos_through_vpn")
            }
            .liftCard(scheme)

            SettingsSection(title: "Sites that skip the VPN", scheme: scheme) {
                VStack(spacing: 0) {
                    let sites = vpn.skippedSites.keys.sorted()
                    if sites.isEmpty {
                        Text("None yet. Turn on \u{201C}Skip the VPN on this site\u{201D} in the browser\u{2019}s menu while you\u{2019}re on one.")
                            .zenFont(15, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    ForEach(sites, id: \.self) { site in
                        if site != sites.first { SettingsHairline(scheme: scheme) }
                        skippedSiteRow(site)
                    }
                }
                .liftCard(scheme)
            }
            .settingsAnchor("vpn_skip_sites")

            Text("Some sites refuse visitors coming from a VPN, or their videos won\u{2019}t play through one. The sites here go out directly, without the VPN, and see your real address. While a video plays, Iris finds the servers its player loads from and asks before they skip the VPN too; the ones you allow are listed under each site.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)

            SettingsSection(title: "Profiles", scheme: scheme) {
                VStack(spacing: 0) {
                    ForEach(vpn.profiles) { profile in
                        if profile.id != vpn.profiles.first?.id { SettingsHairline(scheme: scheme) }
                        profileRow(profile)
                    }
                    if !vpn.profiles.isEmpty { SettingsHairline(scheme: scheme) }
                    Button {
                        newName = ""
                        naming = true
                    } label: {
                        SettingsRow(title: "New profile", systemImage: "plus", scheme: scheme) { EmptyView() }
                    }
                    .buttonStyle(PressedButtonStyle())
                }
                .liftCard(scheme)
            }
            .settingsAnchor("vpn_profiles")

            Text("A profile is a set of servers for one purpose, like \u{201C}Fast\u{201D} with nearby servers for low latency, or one for each country you want to browse from. The servers in the profile in use are tried in order: if one stops answering, the next takes over. If none answers, the VPN turns off and tells you. Switch profiles here or from the browser\u{2019}s menu.\n\nOnly Iris\u{2019}s pages go through the VPN; the rest of the phone doesn\u{2019}t. The configs stay on this phone, in the Keychain.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("New profile", isPresented: $naming) {
            TextField("Name, like Fast", text: $newName)
            Button("Add") { vpn.addProfile(name: newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Add its servers next: tap the profile.")
        }
    }

    private var statusText: String {
        guard let profile = vpn.activeProfile else { return "Add a profile first" }
        if profile.servers.isEmpty { return "Add servers to \u{201C}\(profile.name)\u{201D} first" }
        switch vpn.status {
        case .off: return vpn.isEnabled ? "Starting\u{2026}" : "Off"
        case .connecting(let name): return String(localized: "\(profile.name): connecting to \(name)\u{2026}")
        case .connected(let name): return String(localized: "\(profile.name): connected via \(name)")
        }
    }

    /// A site that skips the VPN, the sites its player took along, and a
    /// button to put it back on the VPN.
    private func skippedSiteRow(_ site: String) -> some View {
        let companions = vpn.skippedSites[site] ?? []
        return HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: site)
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                    .lineLimit(1)
                if !companions.isEmpty {
                    Text("Also: \(companions.joined(separator: ", "))")
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                }
            }
            Spacer(minLength: 8)
            Button {
                withAnimation { vpn.removeSkippedSite(site) }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.red)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Put \(site) back on the VPN"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .frame(minHeight: 52)
    }

    private func profileRow(_ profile: BrowserVPN.Profile) -> some View {
        let inUse = profile.id == vpn.activeProfile?.id
        return HStack(spacing: 0) {
            Button {
                vpn.selectProfile(profile.id)
            } label: {
                Image(systemName: inUse ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(Palette.ink(scheme).opacity(inUse ? 0.9 : 0.35))
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(profile.servers.isEmpty)
            .accessibilityLabel(Text("Use \(profile.name)"))

            NavigationLink {
                BrowserVPNProfilePage(profileID: profile.id, scheme: scheme)
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: profile.name)
                            .zenFont(16, weight: .medium, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme))
                            .lineLimit(1)
                        Text(verbatim: profile.servers.count == 1 ? "1 server" : "\(profile.servers.count) servers")
                            .zenFont(13, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                    }
                    Spacer(minLength: 8)
                    SettingsChevron(scheme: scheme)
                }
                .padding(.trailing, 16)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressedButtonStyle())
        }
    }
}

/// One VPN profile: its name, and its servers in the order they're tried.
private struct BrowserVPNProfilePage: View {
    let profileID: UUID
    let scheme: ColorScheme

    @Bindable private var vpn = BrowserVPN.shared
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingDelete = false
    @State private var error: String?
    @State private var notice: String?
    @State private var scanning = false
    @State private var photo: PhotosPickerItem?
    @State private var renamingServer: UUID?
    @State private var serverName = ""

    private var profile: BrowserVPN.Profile? {
        vpn.profiles.first { $0.id == profileID }
    }

    var body: some View {
        SettingsSubpage(title: LocalizedStringKey(profile?.name ?? "Profile"), scheme: scheme) {
            if let profile {
                content(profile)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            importFiles(result)
        }
        .alert("Rename profile", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { vpn.renameProfile(profileID, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename server", isPresented: Binding(get: { renamingServer != nil }, set: { if !$0 { renamingServer = nil } })) {
            TextField("Name", text: $serverName)
            Button("Save") {
                if let id = renamingServer { vpn.renameServer(id, in: profileID, to: serverName) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                VPNConfigScanner { config in
                    scanning = false
                    add(config, source: .qrCode)
                }
                .ignoresSafeArea()
                .navigationTitle(Text("Scan the config\u{2019}s QR code"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { scanning = false }
                    }
                }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await addFromPhoto(item) }
        }
        .confirmationDialog("Delete this profile and its servers?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete profile", role: .destructive) {
                vpn.removeProfile(profileID)
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func content(_ profile: BrowserVPN.Profile) -> some View {
        let inUse = profile.id == vpn.activeProfile?.id

        VStack(spacing: 0) {
            Button {
                vpn.selectProfile(profile.id)
            } label: {
                SettingsRow(
                    title: inUse ? "In use" : "Use this profile",
                    systemImage: inUse ? "checkmark.circle.fill" : "circle",
                    scheme: scheme
                ) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            .disabled(inUse || profile.servers.isEmpty)
        }
        .liftCard(scheme)

        SettingsSection(title: "Servers, in the order they're tried", scheme: scheme) {
            VStack(spacing: 0) {
                ForEach(Array(profile.servers.enumerated()), id: \.element.id) { index, server in
                    if index > 0 { SettingsHairline(scheme: scheme) }
                    serverRow(server, index: index, count: profile.servers.count)
                }
                if profile.servers.isEmpty {
                    Text("No servers yet. Add Proton VPN\u{2019}s WireGuard configs (.conf files from account.protonvpn.com \u{2192} Downloads \u{2192} WireGuard). Add two or three, so one can take over when another stops answering.")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.65))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
            .liftCard(scheme)
        }

        VStack(spacing: 0) {
            Button { importing = true } label: {
                SettingsRow(title: "Add from Files", systemImage: "doc.badge.plus", scheme: scheme) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            SettingsHairline(scheme: scheme)
            Button { pasteConfig() } label: {
                SettingsRow(title: "Paste a config", systemImage: "doc.on.clipboard", scheme: scheme) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            if VPNConfigQR.canScan {
                SettingsHairline(scheme: scheme)
                Button {
                    error = nil
                    notice = nil
                    scanning = true
                } label: {
                    SettingsRow(title: "Scan a QR code", systemImage: "qrcode.viewfinder", scheme: scheme) { EmptyView() }
                }
                .buttonStyle(PressedButtonStyle())
            }
            SettingsHairline(scheme: scheme)
            PhotosPicker(selection: $photo, matching: .images, photoLibrary: .shared()) {
                SettingsRow(title: "QR code from a screenshot", systemImage: "photo", scheme: scheme) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
        }
        .liftCard(scheme)

        if let error {
            Text(verbatim: error)
                .zenFont(14, design: .rounded)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let notice {
            Text(verbatim: notice)
                .zenFont(14, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        VStack(spacing: 0) {
            Button {
                newName = profile.name
                renaming = true
            } label: {
                SettingsRow(title: "Rename", systemImage: "pencil", scheme: scheme) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            SettingsHairline(scheme: scheme)
            Button { vpn.moveProfile(profile.id, by: -1) } label: {
                SettingsRow(title: "Move up in the list", systemImage: "arrow.up", scheme: scheme) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            .disabled(vpn.profiles.first?.id == profile.id)
            SettingsHairline(scheme: scheme)
            Button { confirmingDelete = true } label: {
                SettingsRow(title: "Delete profile", systemImage: "trash", scheme: scheme, color: .red) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
        }
        .liftCard(scheme)
    }

    private func serverRow(_ server: BrowserVPN.Server, index: Int, count: Int) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "\(index + 1)")
                .zenFont(15, weight: .semibold, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                .frame(width: 22)
            Text(verbatim: server.name)
                .zenFont(16, design: .rounded)
                .foregroundStyle(Palette.ink(scheme))
                .lineLimit(1)
            Spacer()
            Menu {
                Button("Move up", systemImage: "arrow.up") {
                    vpn.moveServer(server.id, in: profileID, by: -1)
                }
                .disabled(index == 0)
                Button("Move down", systemImage: "arrow.down") {
                    vpn.moveServer(server.id, in: profileID, by: 1)
                }
                .disabled(index == count - 1)
                Button("Rename", systemImage: "pencil") {
                    serverName = server.name
                    renamingServer = server.id
                }
                Button("Delete", systemImage: "trash", role: .destructive) {
                    vpn.removeServer(server.id, from: profileID)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                    .frame(width: 36, height: 36)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        error = nil
        guard case .success(let urls) = result else { return }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                error = String(localized: "Couldn\u{2019}t read \(url.lastPathComponent).")
                continue
            }
            if let problem = vpn.addServer(to: profileID, name: url.deletingPathExtension().lastPathComponent, config: text) {
                error = "\(url.lastPathComponent): \(problem)"
            }
        }
    }

    private func pasteConfig() {
        error = nil
        notice = nil
        guard let text = UIPasteboard.general.string else {
            error = String(localized: "The clipboard is empty.")
            return
        }
        add(text, source: .clipboard)
    }

    /// A config that came without a file: named after Proton's device name
    /// or the endpoint, which Rename can change.
    private enum ConfigSource { case qrCode, clipboard, screenshot }

    private func add(_ config: String, source: ConfigSource) {
        error = nil
        notice = nil
        let name = BrowserVPN.suggestedName(for: config) ?? "Server \((profile?.servers.count ?? 0) + 1)"
        if let problem = vpn.addServer(to: profileID, name: name, config: config) {
            error = problem
        } else {
            switch source {
            case .qrCode:
                notice = String(localized: "Added \u{201C}\(name)\u{201D} from the QR code. Rename it from its \u{22EF} menu if you like.")
            case .clipboard:
                notice = String(localized: "Added \u{201C}\(name)\u{201D} from the clipboard. Rename it from its \u{22EF} menu if you like.")
            case .screenshot:
                notice = String(localized: "Added \u{201C}\(name)\u{201D} from the screenshot. Rename it from its \u{22EF} menu if you like.")
            }
        }
    }

    private func addFromPhoto(_ item: PhotosPickerItem) async {
        error = nil
        notice = nil
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            error = String(localized: "Couldn\u{2019}t open that picture.")
            return
        }
        guard let config = VPNConfigQR.config(inImage: data) else {
            error = String(localized: "No WireGuard QR code in that picture.")
            return
        }
        add(config, source: .screenshot)
        if error == nil {
            notice = (notice ?? "") + " You can delete the screenshot now: it holds the server\u{2019}s private key."
        }
    }
}

/// Raindrop.io: the person's own test token, the account it belongs to and
/// the collection ☁ saves into.
private struct RaindropSettingsPage: View {
    let scheme: ColorScheme

    @Bindable private var raindrop = RaindropSettings.shared
    @State private var token = ""
    private var tokenIsBlank: Bool { token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        SettingsSubpage(title: "Raindrop", scheme: scheme) {
            if raindrop.isConnected {
                VStack(spacing: 0) {
                    SettingsRow(
                        title: "Connected",
                        systemImage: "checkmark.circle",
                        scheme: scheme,
                        // Interpolated: the name shows as typed, never read as Markdown.
                        subtitle: "\(raindrop.accountName ?? "Raindrop")"
                    ) { EmptyView() }

                    SettingsHairline(scheme: scheme)

                    SettingsRow(title: "Save to", systemImage: "tray.and.arrow.down", scheme: scheme) {
                        Menu {
                            Button("Unsorted") { raindrop.defaultCollectionID = RaindropCollection.unsorted }
                            RaindropCollectionMenu(collections: raindrop.collections) { raindrop.defaultCollectionID = $0 }
                        } label: {
                            SettingsMenuValue(text: raindrop.defaultCollectionName, scheme: scheme)
                        }
                    }

                    SettingsHairline(scheme: scheme)

                    Button(role: .destructive) {
                        raindrop.disconnect()
                    } label: {
                        SettingsRow(title: "Remove token", systemImage: "xmark.circle", scheme: scheme, color: .red) {
                            EmptyView()
                        }
                    }
                    .buttonStyle(PressedButtonStyle())
                }
                .liftCard(scheme)
                .task { await raindrop.refreshCollections() }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Paste a test token from your own Raindrop app. It stays on this phone, in the Keychain.")
                        .zenFont(15, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.75))
                    SecureField(text: $token) {
                        Text("Test token")
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(14)
                    .background(Palette.ink(scheme).opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if let error {
                        Text(verbatim: error)
                            .zenFont(14, design: .rounded)
                            .foregroundStyle(.red)
                    }
                    Button {
                        Task { await connect() }
                    } label: {
                        Group {
                            if checking {
                                ProgressView().tint(Palette.paper(scheme))
                            } else {
                                Text("Connect")
                                    .zenFont(17, weight: .semibold, design: .rounded)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .foregroundStyle(Palette.paper(scheme))
                        .background(Palette.ink(scheme).opacity(tokenIsBlank ? 0.3 : 1), in: Capsule())
                    }
                    .buttonStyle(PressedButtonStyle())
                    .disabled(tokenIsBlank || checking)
                }
                .padding(16)
                .liftCard(scheme)

                SettingsSection(title: "How to get a test token", scheme: scheme) {
                    Text(verbatim: """
                        1. On raindrop.io, open Settings → Integrations.
                        2. Under For Developers, create a new app (any name).
                        3. Open the app and tap Create test token.
                        4. Copy the token and paste it above.
                        """)
                        .zenFont(15, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.75))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .liftCard(scheme)
                }
            }
        }
    }

    private func connect() async {
        checking = true
        error = nil
        do {
            try await raindrop.connect(token: token)
            token = ""
        } catch {
            self.error = error.localizedDescription
        }
        checking = false
    }
}

/// Translation: the language pages are translated into, automatic
/// translation, and the languages automatic translation leaves alone.
private struct TranslationSettingsPage: View {
    let scheme: ColorScheme

    @Bindable private var settings = TranslationSettings.shared
    @State private var languages: [String] = []

    var body: some View {
        SettingsSubpage(title: "Translation", scheme: scheme) {
            if MiniBrowserModel.canTranslate {
                VStack(spacing: 0) {
                    SettingsRow(title: "Translate to", systemImage: "translate", scheme: scheme) {
                        Menu {
                            Button {
                                settings.targetLanguage = nil
                            } label: {
                                choice("Phone language", selected: settings.targetLanguage == nil)
                            }
                            ForEach(languages, id: \.self) { language in
                                Button {
                                    settings.targetLanguage = language
                                } label: {
                                    choice(
                                        TranslationSettings.displayName(language),
                                        selected: settings.targetLanguage == language
                                    )
                                }
                            }
                        } label: {
                            SettingsMenuValue(text: targetName, scheme: scheme)
                        }
                    }
                    .settingsAnchor("translate_to")

                    SettingsHairline(scheme: scheme)

                    SettingsToggleRow(
                        title: "Translate automatically",
                        systemImage: "wand.and.stars",
                        scheme: scheme,
                        subtitle: "Pages in other languages translate as they open",
                        isOn: $settings.autoTranslate
                    )
                    .settingsAnchor("translate_automatically")
                }
                .liftCard(scheme)

                SettingsSection(title: "Never translate automatically", scheme: scheme) {
                    VStack(spacing: 0) {
                        let codes = TranslationSettings.languageCodes(of: languages)
                        ForEach(Array(codes.enumerated()), id: \.element) { index, code in
                            if index > 0 { SettingsHairline(scheme: scheme) }
                            neverRow(code)
                        }
                        if codes.isEmpty {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 54)
                        }
                    }
                    .liftCard(scheme)
                }
                .settingsAnchor("never_translate")
            } else {
                Text("Translation needs iOS 18 or later.")
                    .zenFont(15, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task {
            languages = await TranslationSettings.supportedLanguages()
        }
    }

    private var targetName: String {
        settings.targetLanguage.map(TranslationSettings.displayName) ?? "Phone language"
    }

    @ViewBuilder
    private func choice(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    /// Tapping the row adds the language to the list or takes it off.
    private func neverRow(_ code: String) -> some View {
        let never = settings.isNeverTranslated(code)
        return Button {
            settings.setNeverTranslated(code, !never)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.coral(scheme))
                    .frame(width: 20)
                    .opacity(never ? 1 : 0)
                Text(TranslationSettings.displayName(code))
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressedButtonStyle())
        .accessibilityAddTraits(never ? .isSelected : [])
    }
}

// MARK: - Row building blocks

/// Uppercase label above a card.
struct SettingsSection<Content: View>: View {
    let title: LocalizedStringKey
    let scheme: ColorScheme
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            IrisSectionLabel(title: title)
            content
        }
    }
}

struct SettingsHairline: View {
    let scheme: ColorScheme

    var body: some View {
        // Starts where the row's text does: after the icon badge in the
        // Iris themes, after the bare symbol in Classic.
        Rectangle()
            .fill(Palette.theme.isClassic ? Palette.ink(scheme).opacity(0.15) : Palette.separator(scheme))
            .frame(height: Palette.theme.isClassic ? 0.5 : 0.75)
            .padding(.leading, Palette.theme.isClassic ? 44 : 56)
    }
}

/// Icon, title and an optional subtitle on the left; the caller supplies what
/// goes on the right. Sized like every other row in the app.
struct SettingsRow<Trailing: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    let scheme: ColorScheme
    var subtitle: LocalizedStringKey? = nil
    var color: Color? = nil
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let tint = color ?? Palette.ink(scheme)
        // Accessibility sizes stack the label over its control; every other
        // size keeps the design's single row, wrapping the label if needed.
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    label(tint: tint)
                    trailing()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 12) {
                    label(tint: tint)
                    Spacer(minLength: 8)
                    trailing()
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: subtitle == nil ? 54 : 62)
        .contentShape(Rectangle())
    }

    private func label(tint: Color) -> some View {
        HStack(spacing: 12) {
            if Palette.theme.isClassic {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint.opacity(0.6))
                    .frame(width: 20, alignment: .center)
            } else {
                IrisIconBadge(systemName: systemImage, tint: color)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(tint)
                if let subtitle {
                    Text(subtitle)
                        .zenFont(12, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                }
            }
        }
    }
}

/// The same row shape, but the whole row toggles and the switch sits right.
struct SettingsToggleRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let scheme: ColorScheme
    var subtitle: LocalizedStringKey? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                // Switched on, the badge fills with its colour.
                IrisIconBadge(systemName: systemImage, isOn: isOn)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .zenFont(16, weight: .medium, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme))
                    if let subtitle {
                        Text(subtitle)
                            .zenFont(12, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                    }
                }
            }
        }
        .tint(Palette.coral(scheme))
        .padding(.horizontal, 16)
        .frame(minHeight: subtitle == nil ? 54 : 62)
    }
}

struct SettingsChevron: View {
    let scheme: ColorScheme

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink(scheme).opacity(0.3))
    }
}

private struct SettingsExternalMark: View {
    let scheme: ColorScheme

    var body: some View {
        Image(systemName: "arrow.up.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.ink(scheme).opacity(0.3))
    }
}

struct SettingsMenuValue: View {
    let text: String
    let scheme: ColorScheme

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
                .zenFont(15.5, design: .rounded)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(Palette.ink(scheme).opacity(0.65))
        .padding(.horizontal, Palette.theme.isClassic ? 0 : 10)
        .padding(.vertical, Palette.theme.isClassic ? 0 : 5)
        .background {
            if !Palette.theme.isClassic {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.liftStrong(scheme))
            }
        }
        // A bigger target than the words alone, so a tap near them counts.
        .padding(.vertical, Palette.theme.isClassic ? 10 : 5)
        .padding(.leading, 12)
        .contentShape(Rectangle())
    }
}

// MARK: - Add custom search engine

/// Own page for adding a user-defined engine. A custom engine is just a URL
/// template with a `{query}` placeholder; the "paste a search link" shortcut
/// derives that template from a real search URL. On success the new engine is
/// selected and this page pops back to the settings screen.
private struct AddSearchEngineView: View {
    @Bindable var model: SettingsModel
    let scheme: ColorScheme

    @Environment(\.dismiss) private var dismiss
    @State private var draftName = ""
    @State private var draftTemplate = ""
    @State private var pastedURL = ""
    @State private var validationError: SearchEngineValidation?
    @State private var didAttemptAdd = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                pasteCard
                orSeparator
                manualCard

                if didAttemptAdd, let validationError {
                    Text(message(for: validationError))
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 4)
                }

                addButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(Palette.background(scheme).ignoresSafeArea())
        .navigationTitle(Text("Add Search Engine"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var pasteCard: some View {
        VStack(spacing: 0) {
            field(
                title: "Paste a search link",
                text: $pastedURL,
                placeholder: "https://example.com/?q=hello",
                hint: "Search once in the engine you want, copy the address, paste it here.",
                isURL: true
            )
        }
        .liftCard(scheme)
        .onChange(of: pastedURL) { _, newValue in
            guard let derived = SearchEngineTemplate.derive(fromPastedURL: newValue) else { return }
            draftTemplate = derived
            if draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let name = SearchEngineTemplate.suggestedName(fromTemplate: derived) {
                draftName = name
            }
            validationError = nil
        }
    }

    private var manualCard: some View {
        VStack(spacing: 0) {
            field(title: "Name", text: $draftName, placeholder: "My search", isURL: false)
            fieldDivider
            field(
                title: "Search URL",
                text: $draftTemplate,
                placeholder: "https://example.com/search?q={query}",
                hint: "Replace the search term with {query}.",
                isURL: true
            )
        }
        .liftCard(scheme)
    }

    private var addButton: some View {
        Button {
            didAttemptAdd = true
            if let error = model.addCustomSearchEngine(name: draftName, template: draftTemplate) {
                validationError = error
            } else {
                dismiss()
            }
        } label: {
            Text("Add Search Engine")
                .zenFont(15.5, weight: .semibold, design: .rounded)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .modifier(DomedFill(shape: RoundedRectangle(cornerRadius: 14, style: .continuous), scheme: scheme, fill: Palette.coral(scheme)))
        }
        .buttonStyle(LiquidPressButtonStyle())
    }

    private var fieldDivider: some View {
        Rectangle()
            .fill(Palette.ink(scheme).opacity(0.15))
            .frame(height: 0.5)
            .padding(.horizontal, 16)
    }

    /// "or enter it manually" — makes it explicit that the shortcut above and
    /// the fields below are two ways to do the same thing, not two steps.
    private var orSeparator: some View {
        HStack(spacing: 10) {
            dividerLine
            Text("or enter it manually")
                .zenFont(12, weight: .medium, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.4))
                .fixedSize(horizontal: false, vertical: true)
            dividerLine
        }
        .padding(.horizontal, 4)
    }

    private var dividerLine: some View {
        Rectangle()
            .fill(Palette.ink(scheme).opacity(0.15))
            .frame(maxWidth: .infinity)
            .frame(height: 0.5)
    }

    private func field(
        title: LocalizedStringKey,
        text: Binding<String>,
        placeholder: String,
        hint: LocalizedStringKey? = nil,
        isURL: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .zenFont(12, weight: .medium, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.5))
            TextField(placeholder, text: text)
                .zenFont(15, design: .rounded)
                .foregroundStyle(Palette.ink(scheme))
                .textInputAutocapitalization(isURL ? .never : .words)
                .autocorrectionDisabled()
                .keyboardType(isURL ? .URL : .default)
            if let hint {
                Text(hint)
                    .zenFont(11, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.4))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func message(for error: SearchEngineValidation) -> LocalizedStringKey {
        switch error {
        case .emptyName: return "Enter a name for the search engine."
        case .invalidURL: return "Enter a valid http:// or https:// URL."
        case .missingPlaceholder: return "Add {query} where the search term should go."
        }
    }
}
