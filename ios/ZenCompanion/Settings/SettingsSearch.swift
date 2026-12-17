import SwiftUI

// MARK: - Settings search

/// A page a search result opens.
enum SettingsPage: String, Hashable {
    case home, search, pagesTabs, appearance, privacy, security, autofill, browsingData
    case vpn, translation, downloads, extensions, userscripts, raindrop, backup

    /// The title of the page's row on the Settings home.
    var title: String {
        switch self {
        case .home: return "Settings"
        case .search: return "settings.search"
        case .pagesTabs: return "settings.pages_tabs"
        case .appearance: return "Appearance"
        case .privacy: return "settings.privacy_blocking"
        case .security: return "Security"
        case .autofill: return "Autofill"
        case .browsingData: return "Browsing data"
        case .vpn: return "Browser VPN"
        case .translation: return "Translation"
        case .downloads: return "Downloads"
        case .extensions: return "Extensions"
        case .userscripts: return "Userscripts"
        case .raindrop: return "Raindrop"
        case .backup: return "Backup"
        }
    }
}

/// One thing Settings search can find: a page, or a row on one.
struct SettingsSearchItem: Hashable, Identifiable {
    let id: String
    /// The row's title key, the one the row itself shows.
    let title: String
    let page: SettingsPage
    /// The `.settingsAnchor` of the row to scroll to and light up; nil opens
    /// the page at its top.
    let anchor: String?
    let symbol: String

    /// More words that find it, comma-separated, in the app's language.
    var keywordsKey: String { "settings_search.keywords.\(id)" }
}

extension SettingsSearchItem {
    /// Everything search finds, in the order results are shown when they
    /// match equally well. A test checks that every anchored row and every
    /// switch on a settings page is here.
    static let all: [SettingsSearchItem] = [
        .init(id: "search", title: "settings.search", page: .search, anchor: nil, symbol: "magnifyingglass"),
        .init(id: "pagesTabs", title: "settings.pages_tabs", page: .pagesTabs, anchor: nil, symbol: "bookmark"),
        .init(id: "appearance", title: "Appearance", page: .appearance, anchor: nil, symbol: "paintbrush"),
        .init(id: "privacy", title: "settings.privacy_blocking", page: .privacy, anchor: nil, symbol: "shield.lefthalf.filled"),
        .init(id: "security", title: "Security", page: .security, anchor: nil, symbol: "lock.rectangle"),
        .init(id: "autofill", title: "Autofill", page: .autofill, anchor: nil, symbol: "person.badge.key"),
        .init(id: "browsingData", title: "Browsing data", page: .browsingData, anchor: nil, symbol: "clock.arrow.circlepath"),
        .init(id: "vpn", title: "Browser VPN", page: .vpn, anchor: nil, symbol: "lock.shield"),
        .init(id: "translation", title: "Translation", page: .translation, anchor: nil, symbol: "translate"),
        .init(id: "downloads", title: "Downloads", page: .downloads, anchor: nil, symbol: "arrow.down.circle"),
        .init(id: "extensions", title: "Extensions", page: .extensions, anchor: nil, symbol: "puzzlepiece.extension"),
        .init(id: "userscripts", title: "Userscripts", page: .userscripts, anchor: nil, symbol: "curlybraces"),
        .init(id: "raindrop", title: "Raindrop", page: .raindrop, anchor: nil, symbol: "cloud"),
        .init(id: "backup", title: "Backup", page: .backup, anchor: nil, symbol: "externaldrive"),
        .init(id: "save_kind", title: "settings.save_kind", page: .home, anchor: "save_kind", symbol: "pin"),
        .init(id: "app_language", title: "App language", page: .home, anchor: "app_language", symbol: "globe"),
        .init(id: "essentials_columns", title: "settings.essentials_columns", page: .home, anchor: "essentials_columns", symbol: "rectangle.grid.3x2"),
        .init(id: "toolbar", title: "settings.toolbar", page: .home, anchor: "toolbar", symbol: "arrow.up.and.down"),
        .init(id: "feedback", title: "legal.feedback", page: .home, anchor: "feedback", symbol: "bubble.left.and.text.bubble.right"),
        .init(id: "whats_new", title: "settings.whats_new", page: .home, anchor: "whats_new", symbol: "sparkles"),
        .init(id: "privacy_policy", title: "legal.privacy", page: .home, anchor: "privacy_policy", symbol: "hand.raised"),
        .init(id: "search_engine", title: "settings.search_engine", page: .search, anchor: "search_engine", symbol: "magnifyingglass"),
        .init(id: "add_search_engine", title: "settings.search_engine.add", page: .search, anchor: "add_search_engine", symbol: "plus"),
        .init(id: "open_into_search", title: "settings.open_into_search", page: .search, anchor: "open_into_search", symbol: "keyboard"),
        .init(id: "keep_only_chosen", title: "settings.keep_only_chosen", page: .pagesTabs, anchor: "keep_only_chosen", symbol: "bookmark"),
        .init(id: "kept_lifetime", title: "settings.kept_lifetime", page: .pagesTabs, anchor: "kept_lifetime", symbol: "clock"),
        .init(id: "external_browser", title: "settings.external_browser", page: .pagesTabs, anchor: "external_browser", symbol: "safari"),
        .init(id: "keep_pages_open", title: "Keep pages open", page: .pagesTabs, anchor: "keep_pages_open", symbol: "moon.zzz"),
        .init(id: "keep_private_tabs", title: "Keep private tabs", page: .pagesTabs, anchor: "keep_private_tabs", symbol: "eye.slash"),
        .init(id: "theme", title: "Theme", page: .appearance, anchor: "theme", symbol: "paintpalette"),
        .init(id: "page_behind_island", title: "Page behind the Dynamic Island", page: .appearance, anchor: "page_behind_island", symbol: "iphone.landscape"),
        .init(id: "ads", title: "blocking.ads", page: .privacy, anchor: "content_blocking", symbol: "hand.raised"),
        .init(id: "trackers", title: "blocking.trackers", page: .privacy, anchor: "content_blocking", symbol: "eye.slash"),
        .init(id: "cookie_banners", title: "blocking.cookie_banners", page: .privacy, anchor: "content_blocking", symbol: "checkmark.seal"),
        .init(id: "extra_noise", title: "Extra fingerprint noise", page: .privacy, anchor: "extra_noise", symbol: "waveform.path"),
        .init(id: "privacy_signals", title: "Privacy signals", page: .privacy, anchor: "privacy_signals", symbol: "hand.raised"),
        .init(id: "clear_website_data", title: "settings.clear_website_data", page: .privacy, anchor: "clear_website_data", symbol: "trash"),
        .init(id: "iris_code", title: "Use an Iris code", page: .security, anchor: "iris_code", symbol: "lock.rectangle"),
        .init(id: "lock_private_tabs", title: "Lock private tabs", page: .security, anchor: "lock_private_tabs", symbol: "lock"),
        .init(id: "lock_contact_info", title: "Lock contact info", page: .security, anchor: "lock_contact_info", symbol: "person.text.rectangle"),
        .init(id: "change_code", title: "Change code", page: .security, anchor: "change_code", symbol: "key"),
        .init(id: "use_passkeys", title: "Use Iris passkeys", page: .autofill, anchor: "use_passkeys", symbol: "person.badge.key"),
        .init(id: "passkey_storage", title: "Store new passkeys in", page: .autofill, anchor: "passkey_storage", symbol: "internaldrive"),
        .init(id: "saved_passkeys", title: "Saved passkeys", page: .autofill, anchor: "saved_passkeys", symbol: "key"),
        .init(id: "sign_in_mode", title: "Sign-ins", page: .autofill, anchor: "sign_in_mode", symbol: "key.fill"),
        .init(id: "copy_site_name", title: "Copy the site\u{2019}s name", page: .autofill, anchor: "copy_site_name", symbol: "doc.on.doc"),
        .init(id: "saved_usernames", title: "Saved usernames", page: .autofill, anchor: "saved_usernames", symbol: "person.crop.circle"),
        .init(id: "saved_passwords", title: "Saved passwords", page: .autofill, anchor: "saved_passwords", symbol: "list.bullet.rectangle"),
        .init(id: "logins_to_move", title: "To move", page: .autofill, anchor: "logins_to_move", symbol: "tray.and.arrow.up"),
        .init(id: "import_csv", title: "Import from a CSV file", page: .autofill, anchor: "import_csv", symbol: "square.and.arrow.down"),
        .init(id: "export_logins", title: "Move to another app", page: .autofill, anchor: "export_logins", symbol: "square.and.arrow.up"),
        .init(id: "contact_info", title: "Name, phone and address", page: .autofill, anchor: "contact_info", symbol: "person.text.rectangle"),
        .init(id: "history", title: "history.title", page: .browsingData, anchor: "history", symbol: "clock.arrow.circlepath"),
        .init(id: "clear_browsing_data", title: "Clear browsing data", page: .browsingData, anchor: "clear_browsing_data", symbol: "trash"),
        .init(id: "forget_private_signins", title: "Forget private sign-ins", page: .browsingData, anchor: "forget_private_signins", symbol: "person.badge.key"),
        .init(id: "export_backup", title: "Export a backup", page: .backup, anchor: "export_backup", symbol: "square.and.arrow.up"),
        .init(id: "backup_password", title: "Backup password", page: .backup, anchor: "backup_password", symbol: "lock"),
        .init(id: "include_passkeys", title: "Include passkeys", page: .backup, anchor: "include_passkeys", symbol: "person.badge.key"),
        .init(id: "include_logins", title: "Include saved logins", page: .backup, anchor: "include_logins", symbol: "key.fill"),
        .init(id: "automatic_backup", title: "Automatic backup", page: .backup, anchor: "automatic_backup", symbol: "clock.arrow.circlepath"),
        .init(id: "download_folder", title: "Save to", page: .downloads, anchor: "download_folder", symbol: "folder"),
        .init(id: "downloads_at_once", title: "Downloads at once", page: .downloads, anchor: "downloads_at_once", symbol: "square.stack.3d.down.right"),
        .init(id: "connections_per_file", title: "Connections per file", page: .downloads, anchor: "connections_per_file", symbol: "point.3.connected.trianglepath.dotted"),
        .init(id: "retry_automatically", title: "Retry automatically", page: .downloads, anchor: "retry_automatically", symbol: "arrow.clockwise"),
        .init(id: "find_videos", title: "Find videos on pages", page: .downloads, anchor: "find_videos", symbol: "film.stack"),
        .init(id: "vpn_switch", title: "Browser VPN", page: .vpn, anchor: "vpn_switch", symbol: "lock.shield"),
        .init(id: "block_webrtc", title: "Block WebRTC", page: .vpn, anchor: "block_webrtc", symbol: "phone.down"),
        .init(id: "server_time_zone", title: "Use the server\u{2019}s time zone", page: .vpn, anchor: "server_time_zone", symbol: "clock"),
        .init(id: "videos_through_vpn", title: "Play videos through the VPN", page: .vpn, anchor: "videos_through_vpn", symbol: "play.rectangle"),
        .init(id: "vpn_skip_sites", title: "Sites that skip the VPN", page: .vpn, anchor: "vpn_skip_sites", symbol: "arrow.uturn.right"),
        .init(id: "vpn_profiles", title: "Profiles", page: .vpn, anchor: "vpn_profiles", symbol: "list.bullet"),
        .init(id: "translate_to", title: "Translate to", page: .translation, anchor: "translate_to", symbol: "translate"),
        .init(id: "translate_automatically", title: "Translate automatically", page: .translation, anchor: "translate_automatically", symbol: "wand.and.stars"),
        .init(id: "never_translate", title: "Never translate automatically", page: .translation, anchor: "never_translate", symbol: "nosign"),
        .init(id: "pinned_extensions", title: "Pinned in the menu", page: .extensions, anchor: "pinned_extensions", symbol: "pin"),
        .init(id: "add_extension", title: "Add from Files", page: .extensions, anchor: "add_extension", symbol: "doc.badge.plus"),
        .init(id: "app_store_extensions", title: "Safari extensions from App Store apps", page: .extensions, anchor: "app_store_extensions", symbol: "app.badge"),
        .init(id: "import_userscript", title: "Import a file", page: .userscripts, anchor: "import_userscript", symbol: "doc.badge.plus"),
        .init(id: "update_userscripts", title: "Check for updates", page: .userscripts, anchor: "update_userscripts", symbol: "arrow.triangle.2.circlepath"),
    ]
}

enum SettingsSearch {
    /// The texts an item is found by.
    struct Texts {
        var title: String
        var page: String
        var keywords: String
    }

    /// The item's texts in the app's language.
    static func texts(of item: SettingsSearchItem) -> Texts {
        let keywords = localized(item.keywordsKey)
        return Texts(
            title: localized(item.title),
            page: localized(item.page.title),
            keywords: keywords == item.keywordsKey ? "" : keywords
        )
    }

    private static func localized(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    }

    /// Items with every word of [query] in their title, page or extra words.
    /// Titles that start with the query come first, then titles with a word
    /// that does, then titles that have it, then the rest.
    static func results(
        for query: String,
        in items: [SettingsSearchItem] = SettingsSearchItem.all,
        textsOf: (SettingsSearchItem) -> Texts = SettingsSearch.texts(of:)
    ) -> [SettingsSearchItem] {
        let whole = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let words = whole.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var scored: [(rank: Int, index: Int, item: SettingsSearchItem)] = []
        for (index, item) in items.enumerated() {
            let text = textsOf(item)
            let title = fold(text.title)
            let all = title + " " + fold(text.page) + " " + fold(text.keywords)
            guard words.allSatisfy({ all.contains($0) }) else { continue }
            let rank: Int
            if title.hasPrefix(whole) {
                rank = 0
            } else if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(words[0]) }) {
                rank = 1
            } else if words.allSatisfy({ title.contains($0) }) {
                rank = 2
            } else {
                rank = 3
            }
            scored.append((rank, index, item))
        }
        return scored.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.item)
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

// MARK: - Highlighting a row

extension EnvironmentValues {
    /// The anchor of the row a search result opened, while it lights up.
    @Entry var settingsHighlight: String?
}

extension View {
    /// Marks a row search can scroll to; it lights up briefly when a result
    /// for it is opened.
    func settingsAnchor(_ id: String) -> some View {
        modifier(SettingsAnchor(id: id))
    }
}

private struct SettingsAnchor: ViewModifier {
    let id: String
    @Environment(\.settingsHighlight) private var highlight
    @Environment(\.colorScheme) private var scheme
    @State private var lit = false
    /// Once per visit: coming back from a page further in doesn't light it
    /// again.
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Palette.accent(scheme).opacity(lit ? 0.2 : 0))
                    .allowsHitTesting(false)
            }
            .id(id)
            .task(id: highlight) {
                guard highlight == id, !shown else { return }
                shown = true
                // After the page has scrolled to the row.
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation(.easeOut(duration: 0.25)) { lit = true }
                try? await Task.sleep(for: .seconds(1.6))
                withAnimation(.easeOut(duration: 0.8)) { lit = false }
            }
    }
}

// MARK: - Results

/// The results list that takes the Settings home's place while searching.
struct SettingsSearchResults: View {
    let query: String
    let scheme: ColorScheme
    let onSelect: (SettingsSearchItem) -> Void

    @Environment(\.dismissSearch) private var dismissSearch

    var body: some View {
        let results = SettingsSearch.results(for: query)
        if results.isEmpty {
            ContentUnavailableView.search(text: query)
                .padding(.top, 40)
        } else {
            VStack(spacing: 0) {
                ForEach(results) { item in
                    VStack(spacing: 0) {
                        if item.id != results.first?.id {
                            SettingsHairline(scheme: scheme)
                        }
                        Button {
                            dismissSearch()
                            onSelect(item)
                        } label: {
                            SettingsRow(
                                title: LocalizedStringKey(item.title),
                                systemImage: item.symbol,
                                scheme: scheme,
                                subtitle: item.anchor == nil ? nil : LocalizedStringKey(item.page.title)
                            ) {
                                SettingsChevron(scheme: scheme)
                            }
                        }
                        .buttonStyle(PressedButtonStyle())
                    }
                }
            }
            .liftCard(scheme)
        }
    }
}
