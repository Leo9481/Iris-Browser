import Foundation
import Observation
import UIKit
import UniformTypeIdentifiers

/// Where downloads go: Z-Browser's own folder (On My iPhone › Z-Browser), a
/// folder the reader picked in Files (kept as a security-scoped bookmark), or
/// Apple's save screen every time. A picked folder that can't be reached any
/// more falls back to Z-Browser's folder, and says so.
@MainActor
@Observable
final class BrowserDownloadFolder {
    static let shared = BrowserDownloadFolder()

    enum Choice: String {
        case appFolder = "app"
        case picked = "picked"
        case ask = "ask"
    }

    /// One file put in place: where it is now, what opens it again, and a
    /// note when it didn't go where it was meant to.
    struct Saved {
        let url: URL
        /// Opened (security-scoped) to reach the file again; nil for the
        /// app's own folder.
        let scope: URL?
        let folderName: String
        let note: String?
    }

    var choice: Choice {
        didSet { UserDefaults.standard.set(choice.rawValue, forKey: Self.choiceKey) }
    }

    /// The picked folder's name, as Files shows it.
    private(set) var pickedName: String?
    /// The last time the picked folder couldn't be used, said in Settings.
    private(set) var problem: String?

    /// Where the save screen last put a file; it opens there next time.
    var lastSaveFolder: URL? {
        get { UserDefaults.standard.string(forKey: Self.lastSaveKey).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { UserDefaults.standard.set(newValue?.path, forKey: Self.lastSaveKey) }
    }

    private static let choiceKey = "downloads.saveTo"
    private static let lastSaveKey = "downloads.lastSaveFolder"
    private static let bookmarkKey = "downloads.folderBookmark"
    private static let nameKey = "downloads.folderName"

    private init() {
        let defaults = UserDefaults.standard
        pickedName = defaults.string(forKey: Self.nameKey)
        var choice = defaults.string(forKey: Self.choiceKey).flatMap(Choice.init(rawValue:)) ?? .appFolder
        if choice == .picked, defaults.data(forKey: Self.bookmarkKey) == nil { choice = .appFolder }
        self.choice = choice
    }

    /// Z-Browser's folder in Files (the app's Documents, shared with Files).
    nonisolated static var appFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    nonisolated static var appFolderName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Iris"
    }

    /// Files' folder picker (UIKit's: SwiftUI's importer shows the folder
    /// but its Open never answers). `done` gets false when the folder
    /// can't be kept; nothing when the reader cancels.
    func presentPicker(done: @escaping (Bool) -> Void) {
        guard let presenter = BrowserDownloads.topViewController() else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        let delegate = FolderPickerDelegate { [weak self] url in
            guard let self else { return }
            self.pickerDelegate = nil
            guard let url else { return }
            done(self.pick(url))
        }
        pickerDelegate = delegate
        picker.delegate = delegate
        presenter.present(picker, animated: true)
    }

    /// Kept while the picker is up: the picker holds its delegate weakly.
    @ObservationIgnored private var pickerDelegate: FolderPickerDelegate?

    /// Takes a folder from Files' picker; false when it can't be kept.
    func pick(_ folder: URL) -> Bool {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? folder.bookmarkData() else { return false }
        UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
        UserDefaults.standard.set(folder.lastPathComponent, forKey: Self.nameKey)
        pickedName = folder.lastPathComponent
        problem = nil
        choice = .picked
        return true
    }

    /// The picked folder, from its bookmark (refreshed when stale).
    private func resolvePicked() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let fresh = try? url.bookmarkData() {
                UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
            }
        }
        return url
    }

    /// Moves a finished file from its staging folder to where downloads go.
    func store(_ file: URL) async -> Saved? {
        var note: String?
        if choice == .picked {
            let name = pickedName ?? "the folder you picked"
            if let folder = resolvePicked() {
                let saved = await Task.detached(priority: .userInitiated) { () -> URL? in
                    let scoped = folder.startAccessingSecurityScopedResource()
                    defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                    var isFolder: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
                        return nil
                    }
                    return Self.move(file, into: folder)
                }.value
                if let saved {
                    problem = nil
                    return Saved(url: saved, scope: folder, folderName: name, note: nil)
                }
            }
            note = String(localized: "Couldn\u{2019}t reach \u{201C}\(name)\u{201D}, so it\u{2019}s in \(Self.appFolderName)\u{2019}s folder instead.")
            problem = String(localized: "The last download couldn\u{2019}t reach \u{201C}\(name)\u{201D} and went to \(Self.appFolderName)\u{2019}s folder. Pick the folder again if it moved.")
        }
        let folder = Self.appFolder
        let saved = await Task.detached(priority: .userInitiated) { Self.move(file, into: folder) }.value
        guard let saved else { return nil }
        return Saved(url: saved, scope: nil, folderName: Self.appFolderName, note: note)
    }

    /// Moves (or, across providers, copies) a file into a folder under a name
    /// that's free there: `report.pdf`, then `report 2.pdf`.
    private nonisolated static func move(_ file: URL, into folder: URL) -> URL? {
        let name = BrowserDownloadPolicy.uniqueFileName(file.lastPathComponent) { candidate in
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path)
        }
        let destination = folder.appendingPathComponent(name)
        var coordinationError: NSError?
        var done = false
        NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &coordinationError) { target in
            do {
                try FileManager.default.moveItem(at: file, to: target)
                done = true
            } catch {
                done = (try? FileManager.default.copyItem(at: file, to: target)) != nil
            }
        }
        return done ? destination : nil
    }
}

/// The folder picker's answer, handed back once.
@MainActor
private final class FolderPickerDelegate: NSObject, UIDocumentPickerDelegate {
    private var answer: ((URL?) -> Void)?

    init(answer: @escaping (URL?) -> Void) { self.answer = answer }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        answer?(urls.first)
        answer = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        answer?(nil)
        answer = nil
    }
}
