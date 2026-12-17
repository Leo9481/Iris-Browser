import Foundation

/// A Safari extension taken out of an App Store app's `.ipa` file. The app
/// is a ZIP archive; its extension is a folder of web files inside it
/// (`Payload/<app>.app/PlugIns/<name>.appex/`, `manifest.json` at its root),
/// stored as plain files: only the app's own programs are encrypted. Only
/// that folder is read, straight from the file on disk, so a large app
/// isn't loaded whole.
enum AppStoreExtension {
    enum Failure: LocalizedError, Equatable {
        case noSafariExtension

        var errorDescription: String? {
            switch self {
            case .noSafariExtension:
                return String(localized: "That app has no Safari extension inside.")
            }
        }
    }

    /// Where an extension sits in an app, from an entry's name: the
    /// extension's folder and the path inside it, or nil for anything else.
    static func place(of name: String) -> (appex: String, inner: String)? {
        let parts = name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 5, parts[0] == "Payload", parts[1].hasSuffix(".app"),
              parts[2] == "PlugIns", parts[3].hasSuffix(".appex")
        else { return nil }
        return (parts[0...3].joined(separator: "/"), parts[4...].joined(separator: "/"))
    }

    /// Whether a file of the extension's folder belongs to the web
    /// extension: not its program (a file with no extension at the top, as
    /// app programs are named), signature or provisioning.
    static func isWebFile(_ inner: String) -> Bool {
        let parts = inner.split(separator: "/")
        guard let first = parts.first else { return false }
        if ["_CodeSignature", "SC_Info"].contains(first) { return false }
        if parts.count == 1 {
            if first == "Info.plist" || first.hasSuffix(".mobileprovision") { return false }
            if !first.contains(".") { return false }
        }
        return true
    }

    /// The app's name, from its folder in the archive.
    static func appName(of appex: String) -> String {
        let parts = appex.split(separator: "/")
        guard parts.count >= 2 else { return appex }
        return String(parts[1].dropLast(".app".count))
    }

    /// The folder in the archive holding the extension: the shallowest
    /// `manifest.json` in any of the app's extensions, usually at the top
    /// of one, sometimes a folder down.
    static func extensionRoot(among paths: [String]) -> (appex: String, base: String)? {
        let found = paths.compactMap { path -> (appex: String, base: String, depth: Int)? in
            guard let place = place(of: path) else { return nil }
            let parts = place.inner.split(separator: "/")
            guard parts.last == "manifest.json", parts.count <= 3 else { return nil }
            let base = ([place.appex] + parts.dropLast().map(String.init)).joined(separator: "/")
            return (place.appex, base, parts.count)
        }
        return found.min { ($0.depth, $0.base) < ($1.depth, $1.base) }.map { ($0.appex, $0.base) }
    }

    /// Writes the app's Safari extension into [folder] and says the app's
    /// name.
    static func extract(fromIPA url: URL, to folder: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard ExtensionPackage.kind(of: data) == .zip else { throw ExtensionPackage.Failure.notAnExtension }
        let all = try ExtensionArchive.entries(in: data) { name in
            place(of: name.replacingOccurrences(of: "\\", with: "/")) != nil
        }
        guard let root = extensionRoot(among: all.filter { !$0.isFolder }.map(\.path)) else {
            throw Failure.noSafariExtension
        }
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let prefix = root.base + "/"
        for entry in all where entry.path.hasPrefix(prefix) {
            let inner = String(entry.path.dropFirst(prefix.count))
            // At the extension's top, its program and signature stay out.
            if root.base == root.appex, !isWebFile(inner) { continue }
            guard !inner.isEmpty else { continue }
            let target = folder.appendingPathComponent(inner, isDirectory: entry.isFolder)
            if entry.isFolder {
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ExtensionArchive.contents(of: entry, in: data).write(to: target)
        }
        return appName(of: root.appex)
    }
}
