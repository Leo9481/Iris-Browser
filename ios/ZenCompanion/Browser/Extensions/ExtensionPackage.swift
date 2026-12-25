import Foundation

/// The file an extension comes in: a ZIP archive (`.zip`, Firefox's `.xpi`)
/// or a Chrome `.crx`, which is a ZIP archive behind a signed header. WebKit
/// reads ZIP archives and folders, so a `.crx` loses its header first.
enum ExtensionPackage {
    /// The most an extension package may weigh: uBlock Origin Lite, one of
    /// the largest, is about 10 MB.
    static let maxBytes = 100 * 1024 * 1024

    enum Kind: Equatable {
        case zip
        case crx
    }

    enum Failure: LocalizedError, Equatable {
        case notAnExtension
        case damagedCRX
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .notAnExtension:
                return String(localized: "That isn\u{2019}t a browser extension: pick a .zip, .xpi or .crx file, or a folder with a manifest.json.")
            case .damagedCRX:
                return String(localized: "That .crx file is damaged or incomplete.")
            case .tooLarge:
                return String(localized: "That extension is too large (more than 100 MB).")
            }
        }
    }

    private static let crxMagic: [UInt8] = Array("Cr24".utf8)
    private static let zipMagics: [[UInt8]] = [
        [0x50, 0x4B, 0x03, 0x04], // a local file header
        [0x50, 0x4B, 0x05, 0x06], // an empty archive's end record
    ]

    static func kind(of data: Data) -> Kind? {
        let head = [UInt8](data.prefix(4))
        if head == crxMagic { return .crx }
        if zipMagics.contains(head) { return .zip }
        return nil
    }

    /// The ZIP archive inside [data]: a `.crx` without its header, or a
    /// ZIP archive as it is.
    static func archive(from data: Data) throws -> Data {
        guard data.count <= maxBytes else { throw Failure.tooLarge }
        switch kind(of: data) {
        case .zip: return data
        case .crx: return try zipData(fromCRX: data)
        case nil: throw Failure.notAnExtension
        }
    }

    /// Strips a `.crx` header. Version 3: magic, version, header length,
    /// then the header (a protobuf of keys and signatures). Version 2:
    /// magic, version, key length, signature length, key, signature. The
    /// ZIP archive follows either way.
    static func zipData(fromCRX data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, Array(bytes[0..<4]) == crxMagic else { throw Failure.damagedCRX }
        let version = readUInt32(bytes, at: 4)
        let start: Int
        switch version {
        case 3:
            start = 12 + Int(readUInt32(bytes, at: 8))
        case 2:
            guard bytes.count >= 16 else { throw Failure.damagedCRX }
            start = 16 + Int(readUInt32(bytes, at: 8)) + Int(readUInt32(bytes, at: 12))
        default:
            throw Failure.damagedCRX
        }
        guard start + 4 <= bytes.count, zipMagics.contains(Array(bytes[start..<start + 4])) else {
            throw Failure.damagedCRX
        }
        return Data(bytes[start...])
    }

    private static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

/// Where an extension can be installed from, read from a link: a Chrome Web
/// Store page, a Firefox Add-ons page, or the file itself.
enum ExtensionLink: Equatable {
    case chromeWebStore(id: String)
    case firefoxAddons(slug: String)
    case direct(URL)

    /// Reads a link someone pasted. Only `https` addresses.
    static func parse(_ text: String) -> ExtensionLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else { return nil }
        if components.scheme == nil, let withScheme = URLComponents(string: "https://" + trimmed) {
            components = withScheme
        }
        guard components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), !host.isEmpty,
              let url = components.url
        else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)

        // chromewebstore.google.com/detail/<name>/<id>, or the older
        // chrome.google.com/webstore/detail/<name>/<id>.
        if host == "chromewebstore.google.com" || host == "chrome.google.com" {
            if let id = parts.last(where: isChromeID) { return .chromeWebStore(id: id) }
            return nil
        }
        // addons.mozilla.org/<locale>/firefox/addon/<slug>/; a link to the
        // file itself (/firefox/downloads/file/…) is downloaded as it is.
        if host == "addons.mozilla.org" {
            if let index = parts.firstIndex(of: "addon"), index + 1 < parts.count {
                return .firefoxAddons(slug: parts[index + 1])
            }
            if parts.contains("downloads") { return .direct(url) }
            return nil
        }
        return .direct(url)
    }

    /// A Chrome extension id: 32 letters from a to p.
    static func isChromeID(_ text: String) -> Bool {
        text.count == 32 && text.allSatisfy { ("a"..."p").contains($0) }
    }

    /// Where the package is downloaded from; a Firefox add-on is looked up
    /// first (`firefoxLookupURL`).
    var downloadURL: URL? {
        switch self {
        case .chromeWebStore(let id):
            var components = URLComponents(string: "https://clients2.google.com/service/update2/crx")!
            components.queryItems = [
                URLQueryItem(name: "response", value: "redirect"),
                // The Chrome version asked for: the store sends nothing for an
                // extension that needs a newer one (Bitwarden needs more than 131).
                URLQueryItem(name: "prodversion", value: "150.0"),
                URLQueryItem(name: "acceptformat", value: "crx2,crx3"),
                URLQueryItem(name: "x", value: "id=\(id)&installsource=ondemand&uc"),
            ]
            return components.url
        case .firefoxAddons:
            return nil
        case .direct(let url):
            return url
        }
    }

    /// The add-on's details in Mozilla's API, which name its current file.
    var firefoxLookupURL: URL? {
        guard case .firefoxAddons(let slug) = self,
              let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        return URL(string: "https://addons.mozilla.org/api/v5/addons/addon/\(encoded)/")
    }

    /// The file address in Mozilla's answer: `current_version.file.url`.
    static func firefoxFileURL(inLookup data: Data) -> URL? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["current_version"] as? [String: Any],
              let file = version["file"] as? [String: Any],
              let text = file["url"] as? String,
              let url = URL(string: text), url.scheme?.lowercased() == "https"
        else { return nil }
        return url
    }

    /// Where it came from, for the review and the extension's page.
    var sourceDescription: String {
        switch self {
        case .chromeWebStore: return String(localized: "Chrome Web Store")
        case .firefoxAddons: return String(localized: "Firefox Add-ons")
        case .direct(let url): return url.host ?? url.absoluteString
        }
    }
}

/// Says which extension a package is across versions, so a new version
/// replaces the installed one: its Firefox id, its Chrome key, the Chrome
/// Web Store id it was downloaded by, or else its name.
enum WebExtensionIdentity {
    static func of(_ manifest: [String: Any], storeID: String?, name: String) -> String {
        for key in ["browser_specific_settings", "applications"] {
            if let gecko = (manifest[key] as? [String: Any])?["gecko"] as? [String: Any],
               let id = gecko["id"] as? String, !id.isEmpty {
                return "gecko:\(id)"
            }
        }
        if let key = manifest["key"] as? String, !key.isEmpty { return "key:\(key)" }
        if let storeID { return "chrome:\(storeID)" }
        return "name:\(name)"
    }
}
