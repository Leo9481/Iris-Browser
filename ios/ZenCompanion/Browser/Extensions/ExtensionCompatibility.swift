import Foundation

/// What in an extension WebKit can't run, put into words for the review
/// before it is installed. Built from plain values (the manifest, and the
/// permission names WebKit kept from it), so it can be tested without
/// WebKit's extension types. A warning only: installing stays allowed.
struct ExtensionCompatibility: Equatable {
    /// The parts that may not work, as the reader would say them.
    let lines: [String]

    var isEmpty: Bool { lines.isEmpty }

    /// [manifest] is the extension's manifest.json. [supported] holds the
    /// permissions WebKit kept from it, required and optional: WebKit drops
    /// the ones it doesn't support, so a permission the manifest asks for
    /// and WebKit didn't keep won't work. Nil judges by the known list only.
    init(manifest: [String: Any], supported: Set<String>?) {
        let asked = Self.permissionNames(manifest["permissions"])
            + Self.permissionNames(manifest["optional_permissions"])
        var missing = asked.filter { name in
            if Self.unsupported.contains(name) { return true }
            guard let supported else { return false }
            return !supported.contains(name)
        }
        missing += Self.unsupportedKeys.filter { manifest[$0] != nil }
        var seen = Set<String>()
        lines = missing.map(Self.title(for:)).filter { seen.insert($0).inserted }
    }

    /// The lines to show: up to [limit] of them, then how many more there are.
    func shown(limit: Int = 5) -> [String] {
        guard lines.count > limit + 1 else { return lines }
        let more = lines.count - limit
        return Array(lines.prefix(limit)) + [String(localized: "and \(more) more")]
    }

    /// Permissions WebKit is known not to run even if it keeps the name:
    /// its `webRequest` only watches requests, it never holds or changes them.
    static let unsupported: Set<String> = ["webRequestBlocking"]

    /// Manifest keys for parts of the browser WebKit doesn't have.
    static let unsupportedKeys = ["side_panel", "sidebar_action", "devtools_page", "omnibox"]

    static func title(for name: String) -> String {
        switch name {
        case "webRequestBlocking":
            return String(localized: "Blocking or changing requests as they\u{2019}re made")
        case "proxy":
            return String(localized: "Changing how the browser connects (proxy)")
        case "downloads", "downloads.open", "downloads.shelf":
            return String(localized: "Managing downloads")
        case "sidePanel", "side_panel", "sidebar_action":
            return String(localized: "A side panel")
        case "debugger", "devtools_page":
            return String(localized: "Developer tools")
        default:
            return name
        }
    }

    /// API permission names from a manifest list: host patterns (Manifest
    /// V2 puts them in the same list) aren't permissions WebKit drops.
    static func permissionNames(_ value: Any?) -> [String] {
        guard let list = value as? [Any] else { return [] }
        return list.compactMap { $0 as? String }.filter { name in
            !name.isEmpty && !name.contains("://") && name != "<all_urls>"
        }
    }
}
