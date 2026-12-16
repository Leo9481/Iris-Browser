import Foundation
import Observation
import Security
import SwiftUI
import WebKit

/// "Stay signed in" for private tabs: for the sites the reader picks, the
/// sign-in cookies outlive the private tab. Only cookies: history, cache and
/// the rest of the site's data still go when the tab closes.
///
/// The cookies are kept in the Keychain, on this iPhone only and never in a
/// backup. Every new private tab gets them before its first page loads, and
/// they follow the site: signing out in a private tab signs out the kept copy
/// too.
@MainActor
@Observable
final class PrivateSignIns {
    static let shared = PrivateSignIns()

    nonisolated static let service = "io.github.leo9481.zenbrowser.privatesignins"
    private static let sitesKey = "privateSignIns.sites"

    /// The sites that stay signed in, by site ("google.com").
    private(set) var sites: Set<String>

    /// Private stores that have their kept cookies (or had none to get).
    @ObservationIgnored private var seeding: [ObjectIdentifier: Task<Void, Never>] = [:]
    @ObservationIgnored private var seeded: Set<ObjectIdentifier> = []
    @ObservationIgnored private var saveTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// The sites each store speaks for: the ones seeded into it, and the one
    /// turned on in its tab. A store opened before a site was chosen has none
    /// of its cookies, so it must never overwrite (or erase) that site's copy.
    @ObservationIgnored private var trackedSites: [ObjectIdentifier: Set<String>] = [:]

    private init() {
        sites = Set(UserDefaults.standard.stringArray(forKey: Self.sitesKey) ?? [])
    }

    func isOn(forHost host: String?) -> Bool {
        guard let site = BrowsingData.site(of: host) else { return false }
        return sites.contains(site)
    }

    /// On: the site's cookies in [store] are kept from now on. Off: the kept
    /// copy goes (the open tab stays signed in until it closes).
    func setOn(_ on: Bool, forHost host: String?, store: WKWebsiteDataStore?) {
        guard let site = BrowsingData.site(of: host) else { return }
        if on {
            sites.insert(site)
            if let store {
                trackedSites[ObjectIdentifier(store), default: []].insert(site)
                Task { await save(from: store) }
            }
        } else {
            sites.remove(site)
            CredentialKeychain.delete(service: Self.service, account: site)
        }
        UserDefaults.standard.set(Array(sites).sorted(), forKey: Self.sitesKey)
    }

    /// Forgets every kept sign-in, and the sites with them.
    func forgetAll() {
        CredentialKeychain.delete(service: Self.service)
        sites = []
        trackedSites = [:]
        UserDefaults.standard.removeObject(forKey: Self.sitesKey)
    }

    // MARK: Private stores

    /// A new private store: its kept cookies go in at once. Its pages wait
    /// for them (`waitUntilReady`), so the first page loads signed in.
    func prepare(_ store: WKWebsiteDataStore) {
        let key = ObjectIdentifier(store)
        guard seeding[key] == nil, !seeded.contains(key) else { return }
        guard !sites.isEmpty else {
            seeded.insert(key)
            return
        }
        let chosen = sites
        trackedSites[key, default: []].formUnion(chosen)
        seeding[key] = Task { [weak self] in
            guard let self else { return }
            for site in chosen {
                for cookie in Self.keptCookies(site: site) {
                    await store.httpCookieStore.setCookie(cookie)
                }
            }
            seeding[key] = nil
            seeded.insert(key)
        }
    }

    func isReady(_ store: WKWebsiteDataStore) -> Bool {
        seeded.contains(ObjectIdentifier(store)) || seeding[ObjectIdentifier(store)] == nil && sites.isEmpty
    }

    func waitUntilReady(_ store: WKWebsiteDataStore) async {
        if seeding[ObjectIdentifier(store)] == nil, !seeded.contains(ObjectIdentifier(store)) {
            prepare(store)
        }
        await seeding[ObjectIdentifier(store)]?.value
    }

    /// The store's cookies changed: the kept copy follows, a moment later.
    func cookiesChanged(in store: WKWebsiteDataStore) {
        let key = ObjectIdentifier(store)
        guard !sites.isEmpty, seeded.contains(key) else { return }
        saveTasks[key]?.cancel()
        saveTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.save(from: store)
        }
    }

    /// The store is about to be emptied: a last copy first.
    func storeWillClose(_ store: WKWebsiteDataStore) async {
        let key = ObjectIdentifier(store)
        saveTasks[key]?.cancel()
        saveTasks[key] = nil
        if seeded.contains(key) { await save(from: store) }
        seeded.remove(key)
        seeding[key]?.cancel()
        seeding[key] = nil
        trackedSites[key] = nil
    }

    private func save(from store: WKWebsiteDataStore) async {
        let chosen = sites.intersection(trackedSites[ObjectIdentifier(store)] ?? [])
        guard !chosen.isEmpty else { return }
        let cookies = await store.httpCookieStore.allCookies()
        for site in chosen {
            let mine = cookies.filter { Self.cookie($0, isFor: site) }
            let values = mine.compactMap(Self.values(of:))
            // Only while the site is still chosen: turned off meanwhile,
            // nothing comes back.
            guard sites.contains(site) else { continue }
            if values.isEmpty {
                CredentialKeychain.delete(service: Self.service, account: site)
            } else if let data = try? JSONEncoder().encode(values) {
                _ = CredentialKeychain.set(
                    data, service: Self.service, account: site,
                    accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                )
            }
        }
    }

    // MARK: Cookies

    nonisolated static func cookie(_ cookie: HTTPCookie, isFor site: String) -> Bool {
        var domain = cookie.domain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        return BrowsingData.host(domain, isIn: site)
    }

    private static func values(of cookie: HTTPCookie) -> [String: BackupValue]? {
        guard let properties = cookie.properties else { return nil }
        var kept: [String: BackupValue] = [:]
        for (key, value) in properties {
            if let value = BackupValue(value) { kept[key.rawValue] = value }
        }
        return kept
    }

    private static func keptCookies(site: String) -> [HTTPCookie] {
        guard let data = CredentialKeychain.get(service: service, account: site),
              let list = try? JSONDecoder().decode([[String: BackupValue]].self, from: data) else { return [] }
        return list.compactMap { properties in
            var raw: [HTTPCookiePropertyKey: Any] = [:]
            for (key, value) in properties { raw[HTTPCookiePropertyKey(key)] = value.plist }
            return HTTPCookie(properties: raw)
        }
    }
}

/// Tells `PrivateSignIns` when a private store's cookies change.
final class PrivateCookieWatcher: NSObject, WKHTTPCookieStoreObserver {
    private weak var store: WKWebsiteDataStore?

    init(store: WKWebsiteDataStore) {
        self.store = store
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in
            guard let store = self?.store else { return }
            PrivateSignIns.shared.cookiesChanged(in: store)
        }
    }
}

/// "Stay signed in" in a private page's menu, for the site on screen.
struct PrivateSignInRow: View {
    let model: MiniBrowserModel
    let ink: Color

    var body: some View {
        let host = model.blockingHost
        // Read from the observable store here, so the switch always shows
        // the site as it is, whatever was chosen in another tab.
        let isOn = PrivateSignIns.shared.isOn(forHost: host)
        HStack(spacing: 12) {
            MenuRowIcon(systemName: "person.badge.key")
            VStack(alignment: .leading, spacing: 2) {
                Text("Stay signed in")
                    .zenFont(16, weight: .medium, design: .rounded)
                Text("Keeps \(MiniBrowserTopBar.domain(of: model.effectiveURL))'s sign-in for private tabs")
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Color.primary.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(
                "",
                isOn: Binding(
                    get: { isOn },
                    set: { on in
                        PrivateSignIns.shared.setOn(
                            on, forHost: host,
                            store: model.webView?.configuration.websiteDataStore
                        )
                    }
                )
            )
            .labelsHidden()
            .tint(Palette.switchTint(ink: ink))
            .accessibilityLabel(Text("Stay signed in"))
        }
        .id(BrowsingData.site(of: host))
        .foregroundStyle(Color.primary)
        .frame(minHeight: 44)
        .disabled(host == nil)
    }
}
