import SwiftUI

/// Sites whose pages leave the history once they are no longer open: when
/// their last tab closes, when the app goes to the background (for sites no
/// tab shows), and when the app starts (for all of them, since an app ended
/// from the app switcher is never told). A site covers its subdomains:
/// `youtube.com` takes `m.youtube.com` with it. The list stays on the phone.
@MainActor
enum HistoryAutoDelete {
    /// The chosen sites, observed: a switch showing one redraws when it
    /// changes, wherever it changed.
    @Observable
    final class SiteList {
        private static let key = "historyAutoDelete.sites"

        private(set) var sites: Set<String>

        init() {
            sites = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
        }

        func set(_ on: Bool, site: String) {
            if on { sites.insert(site) } else { sites.remove(site) }
            UserDefaults.standard.set(Array(sites).sorted(), forKey: Self.key)
        }
    }

    static let list = SiteList()

    static var sites: Set<String> { list.sites }

    static func isOn(forHost host: String?) -> Bool {
        guard let site = site(of: host) else { return false }
        return sites.contains(site)
    }

    static func setOn(_ on: Bool, forHost host: String?) {
        guard let site = site(of: host) else { return }
        list.set(on, site: site)
    }

    /// The site a host belongs to, as Browsing Data counts it.
    nonisolated static func site(of host: String?) -> String? {
        BrowsingData.site(of: host)
    }

    nonisolated static func host(_ host: String, isIn site: String) -> Bool {
        BrowsingData.host(host, isIn: site)
    }

    /// Removes the chosen sites from history, except those a page in
    /// `open` still shows.
    static func clean(keepingOpen open: [URL?] = []) {
        let chosen = sites
        guard !chosen.isEmpty else { return }
        let stillOpen = Set(open.compactMap { site(of: $0?.host) })
        let gone = chosen.subtracting(stillOpen)
        guard !gone.isEmpty else { return }
        BrowserHistoryStore.shared.removeVisits { visit in
            guard let host = URL(string: visit.url)?.host else { return false }
            return gone.contains { Self.host(host, isIn: $0) }
        }
    }
}

/// The switch in the browser menu, for the site on screen.
struct HistoryAutoDeleteRow: View {
    let host: String?
    let ink: Color

    var body: some View {
        // Read here, in the body, so the switch follows the list and the
        // page: it showed "off" for a site that was on when it read the
        // setting only inside its binding.
        let site = HistoryAutoDelete.site(of: host)
        let isOn = site.map { HistoryAutoDelete.list.sites.contains($0) } ?? false
        HStack(spacing: 12) {
            MenuRowIcon(systemName: "clock.badge.xmark")
            VStack(alignment: .leading, spacing: 1) {
                Text("Forget in history")
                    .zenFont(16, weight: .medium, design: .rounded)
                if let site {
                    Text("\(site), when its tabs close")
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            Toggle(
                "Forget in history",
                isOn: Binding(
                    get: { isOn },
                    set: { on in HistoryAutoDelete.setOn(on, forHost: host) }
                )
            )
            .labelsHidden()
            .tint(Palette.switchTint(ink: ink))
            // A fresh switch for each site, never one still showing the last.
            .id(site)
        }
        .foregroundStyle(Color.primary)
        .frame(minHeight: 44)
        .disabled(host == nil)
    }
}
