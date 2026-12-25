import Foundation

/// What an extension asks for, put into words for the review before it is
/// installed and for its page in Settings. Built from plain strings (the
/// manifest's permission names and match patterns), so it doesn't need
/// WebKit's extension types and is the same on every iOS version.
struct ExtensionPermissionReview: Equatable {
    struct Item: Equatable, Identifiable {
        /// The manifest's own name for it, e.g. `tabs`.
        let id: String
        let title: String
        /// Reaches into pages or what the reader does: listed first and marked.
        let isSensitive: Bool
    }

    /// The API permissions it asks for, sensitive ones first.
    let permissions: [Item]
    /// The sites it asks to reach, as the reader would say them
    /// (`*.example.com`), sorted; empty when it asks for every site.
    let sites: [String]
    /// It asks to reach every website.
    let allSites: Bool
    /// What it may ask for later, while it runs: each one is asked then.
    let optionalPermissions: [Item]
    let optionalSites: [String]
    let optionalAllSites: Bool

    /// The permissions and match patterns granted when the reader agrees:
    /// what it asks for up front, never the optional ones.
    let grantedPermissions: [String]
    let grantedMatchPatterns: [String]

    init(
        permissions: [String], matchPatterns: [String],
        optionalPermissions: [String] = [], optionalMatchPatterns: [String] = []
    ) {
        let requested = Self.unique(permissions)
        self.permissions = Self.items(requested)
        let patterns = Self.unique(matchPatterns)
        let everySite = patterns.contains(where: Self.matchesAllSites)
        let siteList = everySite ? [] : Self.siteNames(patterns)
        allSites = everySite
        sites = siteList

        let optional = Self.unique(optionalPermissions).filter { !requested.contains($0) }
        self.optionalPermissions = Self.items(optional)
        let optionalPatterns = Self.unique(optionalMatchPatterns).filter { !patterns.contains($0) }
        let optionalEverySite = !everySite && optionalPatterns.contains(where: Self.matchesAllSites)
        optionalAllSites = optionalEverySite
        optionalSites = optionalEverySite ? [] : Self.siteNames(optionalPatterns).filter { !siteList.contains($0) }

        grantedPermissions = requested
        grantedMatchPatterns = patterns
    }

    /// Nothing to show: no permissions and no sites.
    var asksForNothing: Bool { permissions.isEmpty && sites.isEmpty && !allSites }

    /// What [newer] asks for that this one didn't: an update's additions.
    func added(in newer: ExtensionPermissionReview) -> [String] {
        var lines = newer.permissions.filter { item in !permissions.contains { $0.id == item.id } }.map(\.title)
        if newer.allSites, !allSites {
            lines.append(String(localized: "Every website"))
        } else if !newer.allSites {
            lines += newer.sites.filter { !sites.contains($0) && !allSites }
        }
        return lines
    }

    // MARK: - Reading patterns

    /// `<all_urls>`, or a pattern for every host on the web's schemes.
    static func matchesAllSites(_ pattern: String) -> Bool {
        if pattern == "<all_urls>" { return true }
        guard let parts = parse(pattern) else { return false }
        return parts.host == "*" && ["*", "http", "https"].contains(parts.scheme)
    }

    /// The sites in [patterns] as a reader would name them: the host, with
    /// `*.` for its subdomains. Patterns that don't read are shown as they are.
    static func siteNames(_ patterns: [String]) -> [String] {
        let names = patterns.map { pattern -> String in
            guard let parts = parse(pattern), !parts.host.isEmpty else { return pattern }
            return parts.host
        }
        return unique(names).sorted()
    }

    /// `scheme://host/path` split up; nil when [pattern] isn't one.
    static func parse(_ pattern: String) -> (scheme: String, host: String, path: String)? {
        guard let schemeEnd = pattern.range(of: "://") else { return nil }
        let scheme = String(pattern[..<schemeEnd.lowerBound]).lowercased()
        let rest = pattern[schemeEnd.upperBound...]
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        let host = String(rest[..<slash]).lowercased()
        let path = String(rest[slash...])
        guard !scheme.isEmpty else { return nil }
        return (scheme, host, path.isEmpty ? "/" : path)
    }

    // MARK: - Naming permissions

    /// Permissions that reach into pages or into what the reader does.
    static let sensitive: Set<String> = [
        "tabs", "scripting", "webNavigation", "webRequest", "webRequestBlocking", "cookies", "history",
        "clipboardRead", "nativeMessaging", "downloads", "management", "privacy", "proxy", "debugger",
    ]

    static func title(for permission: String) -> String {
        switch permission {
        case "tabs": return String(localized: "See the addresses and titles of your tabs")
        case "activeTab": return String(localized: "Work on the tab you\u{2019}re on when you use it")
        case "storage": return String(localized: "Store its data on this device")
        case "unlimitedStorage": return String(localized: "Store any amount of data on this device")
        case "scripting": return String(localized: "Run its code on the websites it can reach")
        case "webNavigation": return String(localized: "See which pages you open")
        case "webRequest", "webRequestBlocking": return String(localized: "See the requests websites make")
        case "declarativeNetRequest", "declarativeNetRequestWithHostAccess", "declarativeNetRequestFeedback":
            return String(localized: "Block or change what websites load")
        case "cookies": return String(localized: "Read and change websites\u{2019} cookies")
        case "contextMenus", "menus": return String(localized: "Add items to menus")
        case "alarms": return String(localized: "Run tasks on a schedule")
        case "clipboardWrite": return String(localized: "Copy text to the clipboard")
        case "clipboardRead": return String(localized: "Read the clipboard")
        case "nativeMessaging": return String(localized: "Talk to apps on this device")
        case "notifications": return String(localized: "Show notifications")
        default: return permission
        }
    }

    private static func items(_ names: [String]) -> [Item] {
        names
            .map { Item(id: $0, title: title(for: $0), isSensitive: sensitive.contains($0)) }
            .sorted { lhs, rhs in
                if lhs.isSensitive != rhs.isSensitive { return lhs.isSensitive }
                return lhs.id < rhs.id
            }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
