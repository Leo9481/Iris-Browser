import Foundation
import Observation

/// How an extension's popup, often made for a wider desktop window, fits
/// the sheet it opens in.
enum WebExtensionPopupSize: String, CaseIterable, Identifiable {
    /// Its own width when that fits, stretched to the sheet. A wider one is
    /// laid out at its own width, no wider than `widestLayout`, and scaled
    /// down to the sheet.
    case fit
    /// Its own width always, scaled down to the sheet when wider.
    case designed
    /// The sheet's width at full size: what's wider reflows.
    case full

    var id: String { rawValue }

    /// Widest layout `fit` scales down: on a phone, a little over 80%.
    static let widestLayout: Double = 480
}

/// One installed browser extension: its switches, what the reader let it
/// do, and where its package is kept. The package itself (a ZIP archive or
/// a folder) sits next to the list in Application Support.
struct InstalledWebExtension: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var version: String?
    var enabled: Bool
    /// Off unless the reader turns it on: private tabs keep nothing.
    var runsInPrivateTabs: Bool
    var installedAt: Date
    var updatedAt: Date
    /// The link it was installed from; nil for a file from this device.
    var sourceURL: URL?
    /// Where it came from, in words: a store's name, a site, or a file name.
    var sourceName: String
    /// The package's name in the extensions folder: `<id>.zip`, or `<id>`
    /// for an extension installed from a folder.
    var packageName: String
    /// Says which extension this is across updates: its Firefox id, its
    /// Chrome key or store id, or its name.
    var identity: String
    /// What the reader allowed: manifest permission names and match patterns.
    var grantedPermissions: [String]
    var grantedMatchPatterns: [String]
    /// How its popup fits the sheet: a `WebExtensionPopupSize` raw value,
    /// nil for the default. Text, so a value this version doesn't know
    /// can't make the list unreadable.
    var popupSize: String?

    var isFolder: Bool { !packageName.hasSuffix(".zip") }
    var popupFit: WebExtensionPopupSize { popupSize.flatMap(WebExtensionPopupSize.init(rawValue:)) ?? .fit }
}

/// The installed extensions, kept in Application Support. Loading them into
/// WebKit is `WebExtensionHost`'s work (iOS 18.4 and later); this list is
/// the same on every version, so backups carry it either way.
@MainActor
@Observable
final class WebExtensionStore {
    static let shared = WebExtensionStore()

    private(set) var extensions: [InstalledWebExtension] = []
    /// Goes up with every change; the host reloads what changed.
    private(set) var revision = 0

    @ObservationIgnored let directory: URL?

    init(directory: URL? = WebExtensionStore.defaultDirectory) {
        self.directory = directory
        if let listURL, let data = try? Data(contentsOf: listURL) {
            if let saved = try? JSONDecoder().decode([InstalledWebExtension].self, from: data) {
                extensions = saved
            } else {
                // Kept aside rather than written over by the next save.
                let aside = listURL.appendingPathExtension("unreadable")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: listURL, to: aside)
            }
        }
    }

    static func inMemory() -> WebExtensionStore { WebExtensionStore(directory: nil) }

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebExtensions", isDirectory: true)
    }

    private var listURL: URL? { directory?.appendingPathComponent("extensions.json") }

    func packageURL(of item: InstalledWebExtension) -> URL? {
        directory?.appendingPathComponent(item.packageName, isDirectory: item.isFolder)
    }

    func item(_ id: UUID) -> InstalledWebExtension? {
        extensions.first { $0.id == id }
    }

    /// The installed extension with the same identity, which a new one replaces.
    func item(identity: String) -> InstalledWebExtension? {
        extensions.first { $0.identity == identity }
    }

    var hasEnabled: Bool { extensions.contains(where: \.enabled) }
    var hasEnabledInPrivateTabs: Bool { extensions.contains { $0.enabled && $0.runsInPrivateTabs } }

    // MARK: - Managing

    func setEnabled(_ enabled: Bool, for id: UUID) {
        update(id) { $0.enabled = enabled }
    }

    func setRunsInPrivateTabs(_ allowed: Bool, for id: UUID) {
        update(id) { $0.runsInPrivateTabs = allowed }
    }

    func setPopupSize(_ size: WebExtensionPopupSize, for id: UUID) {
        update(id) { $0.popupSize = size == .fit ? nil : size.rawValue }
    }

    /// Adds what the reader allowed while it ran (`permissions.request`).
    func grant(permissions: [String], matchPatterns: [String], to id: UUID) {
        update(id) { item in
            item.grantedPermissions = Self.merge(item.grantedPermissions, permissions)
            item.grantedMatchPatterns = Self.merge(item.grantedMatchPatterns, matchPatterns)
        }
    }

    /// Adds [item] with the package at [package], moved into the folder.
    /// An extension with the same id is replaced, package and all.
    func add(_ item: InstalledWebExtension, package: URL) throws {
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.excludeFromBackup(directory)
            if let old = self.item(item.id), let oldURL = packageURL(of: old) {
                try? FileManager.default.removeItem(at: oldURL)
            }
            guard let target = packageURL(of: item) else { return }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: package, to: target)
        }
        if let index = extensions.firstIndex(where: { $0.id == item.id }) {
            extensions[index] = item
        } else {
            extensions.append(item)
        }
        changed()
    }

    /// Keeps [folder] as the package of an extension installed as a ZIP
    /// archive, in place of the archive: the compatibility layer needs a
    /// folder. Same id, so its storage and grants stay as they were.
    func adoptFolder(_ folder: URL, for id: UUID) throws {
        guard directory != nil, let index = extensions.firstIndex(where: { $0.id == id }),
              !extensions[index].isFolder
        else { return }
        var item = extensions[index]
        let archive = packageURL(of: item)
        item.packageName = id.uuidString
        guard let target = packageURL(of: item) else { return }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: folder, to: target)
        if let archive { try? FileManager.default.removeItem(at: archive) }
        extensions[index] = item
        changed()
    }

    func remove(_ id: UUID) {
        guard let item = item(id) else { return }
        if let url = packageURL(of: item) { try? FileManager.default.removeItem(at: url) }
        SavedExtensionLog.remove(for: id)
        extensions.removeAll { $0.id == id }
        changed()
    }

    private func update(_ id: UUID, _ change: (inout InstalledWebExtension) -> Void) {
        guard let index = extensions.firstIndex(where: { $0.id == id }) else { return }
        var item = extensions[index]
        change(&item)
        guard item != extensions[index] else { return }
        extensions[index] = item
        changed()
    }

    private func changed() {
        revision += 1
        guard let listURL, let data = try? JSONEncoder().encode(extensions) else { return }
        try? FileManager.default.createDirectory(at: listURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: listURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func merge(_ a: [String], _ b: [String]) -> [String] {
        a + b.filter { !a.contains($0) }
    }

    /// In Z-Browser's own backups instead of iCloud's.
    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    // MARK: - Backups

    /// One extension in a backup: its entry and its package, as the ZIP
    /// archive or as the folder's files by path.
    struct BackupItem: Codable {
        var item: InstalledWebExtension
        var archive: Data?
        var files: [String: Data]?
    }

    /// The most a backup carries for one extension. A larger one is left
    /// out (its entry says where it came from in the backup preview).
    static let maxBackupBytes = 40 * 1024 * 1024

    /// The extensions with their packages, as JSON text, for a backup.
    func backupText() -> String? {
        guard !extensions.isEmpty else { return nil }
        let items: [BackupItem] = extensions.compactMap { item in
            guard let url = packageURL(of: item) else { return nil }
            if item.isFolder {
                guard let files = Self.files(in: url) else { return nil }
                return BackupItem(item: item, archive: nil, files: files)
            }
            guard let data = try? Data(contentsOf: url), data.count <= Self.maxBackupBytes else { return nil }
            return BackupItem(item: item, archive: data, files: nil)
        }
        guard !items.isEmpty else { return nil }
        return (try? JSONEncoder().encode(items)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The extensions in a backup's JSON text, or nil when it doesn't read.
    nonisolated static func items(inBackup text: String?) -> [BackupItem]? {
        guard let data = text?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([BackupItem].self, from: data)
    }

    /// Takes the extensions from a backup, when they read back. Those from
    /// a part nobody could have sealed ([trusted] false) come back turned
    /// off, for the reader to look at before they run. Each replaces an
    /// installed one with the same id.
    func restore(_ text: String?, trusted: Bool) {
        guard let items = Self.items(inBackup: text), directory != nil else { return }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("extension-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for backup in items {
            var item = backup.item
            if !trusted { item.enabled = false }
            // Only a plain file name: a backup can't write elsewhere.
            let expected = item.id.uuidString + (backup.archive == nil ? "" : ".zip")
            item.packageName = expected
            let package = staging.appendingPathComponent(expected, isDirectory: backup.archive == nil)
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                if let archive = backup.archive {
                    try archive.write(to: package)
                } else if let files = backup.files {
                    try Self.write(files, into: package)
                } else {
                    continue
                }
                try add(item, package: package)
            } catch {
                continue
            }
        }
    }

    /// Every regular file under [folder] by its relative path (links are
    /// skipped); nil past the size cap.
    static func files(in folder: URL) -> [String: Data]? {
        guard let enumerator = FileManager.default.enumerator(atPath: folder.path) else { return nil }
        var files: [String: Data] = [:]
        var total = 0
        while let relative = enumerator.nextObject() as? String {
            guard enumerator.fileAttributes?[.type] as? FileAttributeType == .typeRegular,
                  let data = try? Data(contentsOf: folder.appendingPathComponent(relative))
            else { continue }
            total += data.count
            guard total <= maxBackupBytes else { return nil }
            files[relative] = data
        }
        return files
    }

    /// Writes [files] under [folder], refusing paths that would leave it.
    static func write(_ files: [String: Data], into folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = folder.standardizedFileURL.path
        for (path, data) in files {
            let target = folder.appendingPathComponent(path).standardizedFileURL
            guard target.path.hasPrefix(base + "/"), !path.hasPrefix("/") else { continue }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
    }
}
