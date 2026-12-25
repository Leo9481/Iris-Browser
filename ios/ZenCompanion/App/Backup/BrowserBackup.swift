import BackgroundTasks
import Foundation
import Observation
import UIKit
import UniformTypeIdentifiers

/// One backup file: the app's settings, site permissions and open normal
/// tabs, as versioned JSON (`Z-Browser-backup-YYYY-MM-DD.json`), so later
/// builds can still read older backups.
///
/// With a backup password, it also holds a locked part (`BackupVault`):
/// sign-ins, the VPN configs, cookies, history, private tabs, and the open
/// normal tabs too (an address can carry a sign-in link). Without one, the
/// locked things stay out. Caches and thumbnails never go in.
struct BackupFile: Codable {
    static let format = "z-browser-backup"
    static let currentVersion = 1

    struct Tab: Codable, Equatable {
        let url: URL
        let title: String
    }

    var format = BackupFile.format
    var version = BackupFile.currentVersion
    var createdAt: Date
    var appVersion: String
    /// The app's own settings.
    var settings: [String: BackupValue]
    /// Settings shared with the share extension (the app group).
    var sharedSettings: [String: BackupValue]
    /// The site permissions file, as its JSON text.
    var sitePermissions: String?
    /// The installed userscripts, as JSON text, when there's no backup
    /// password (with one, they're in the locked part, where nobody can
    /// change them unseen). Optional: older backups have none.
    var userScripts: String?
    /// The installed browser extensions with their packages and switches,
    /// as JSON text, on the same terms as `userScripts`. Optional: older
    /// backups have none.
    var webExtensions: String?
    /// Open normal tabs, in their order; empty when the locked part has them.
    var tabs: [Tab]
    /// The locked part; nil when no backup password was set.
    var vault: SealedVault?
}

/// A settings value as JSON: its kind and the value, so a Bool stays a Bool
/// and a date stays a date on the way back.
indirect enum BackupValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case date(Date)
    case data(Data)
    case array([BackupValue])
    case dictionary([String: BackupValue])

    private enum Kind: String, Codable {
        case bool, int, double, string, date, data, array, dictionary
    }

    private enum CodingKeys: String, CodingKey { case type, value }

    init?(_ any: Any) {
        switch any {
        case let text as String:
            self = .string(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
        case let date as Date:
            self = .date(date)
        case let data as Data:
            self = .data(data)
        case let list as [Any]:
            self = .array(list.compactMap(BackupValue.init))
        case let table as [String: Any]:
            self = .dictionary(table.compactMapValues(BackupValue.init))
        default:
            return nil
        }
    }

    /// The value as UserDefaults stores it.
    var plist: Any {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .string(let value): return value
        case .date(let value): return value
        case .data(let value): return value
        case .array(let values): return values.map(\.plist)
        case .dictionary(let values): return values.mapValues(\.plist)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .bool: self = .bool(try container.decode(Bool.self, forKey: .value))
        case .int: self = .int(try container.decode(Int.self, forKey: .value))
        case .double: self = .double(try container.decode(Double.self, forKey: .value))
        case .string: self = .string(try container.decode(String.self, forKey: .value))
        case .date: self = .date(try container.decode(Date.self, forKey: .value))
        case .data: self = .data(try container.decode(Data.self, forKey: .value))
        case .array: self = .array(try container.decode([BackupValue].self, forKey: .value))
        case .dictionary: self = .dictionary(try container.decode([String: BackupValue].self, forKey: .value))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let value): try container.encode(Kind.bool, forKey: .type); try container.encode(value, forKey: .value)
        case .int(let value): try container.encode(Kind.int, forKey: .type); try container.encode(value, forKey: .value)
        case .double(let value): try container.encode(Kind.double, forKey: .type); try container.encode(value, forKey: .value)
        case .string(let value): try container.encode(Kind.string, forKey: .type); try container.encode(value, forKey: .value)
        case .date(let value): try container.encode(Kind.date, forKey: .type); try container.encode(value, forKey: .value)
        case .data(let value): try container.encode(Kind.data, forKey: .type); try container.encode(value, forKey: .value)
        case .array(let value): try container.encode(Kind.array, forKey: .type); try container.encode(value, forKey: .value)
        case .dictionary(let value): try container.encode(Kind.dictionary, forKey: .type); try container.encode(value, forKey: .value)
        }
    }
}

/// Making and restoring backups, by hand and on a schedule.
@MainActor
@Observable
final class BrowserBackup {
    static let shared = BrowserBackup()

    enum Frequency: String, CaseIterable, Identifiable {
        case off, daily, weekly, monthly
        var id: String { rawValue }

        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .daily: String(localized: "Every day")
            case .weekly: String(localized: "Every week")
            case .monthly: String(localized: "Every month")
            }
        }

        var interval: TimeInterval? {
            switch self {
            case .off: nil
            case .daily: 24 * 3600
            case .weekly: 7 * 24 * 3600
            case .monthly: 30 * 24 * 3600
            }
        }
    }

    /// Automatic backups kept in the folder; older ones are deleted.
    nonisolated static let keptBackups = 5

    var frequency: Frequency {
        didSet {
            UserDefaults.standard.set(frequency.rawValue, forKey: Keys.frequency)
            runIfDue()
            scheduleBackgroundBackup()
        }
    }

    /// The background task iOS may wake the app for (Info.plist names it).
    nonisolated static let backgroundTaskID = "io.github.leo9481.zenbrowser.backup"
    private(set) var folderName: String?
    private(set) var lastBackup: Date?
    /// Why the last automatic backup didn't happen, until one does.
    private(set) var problem: String?
    private(set) var isRunning = false
    /// A backup password is set: backups carry the locked part.
    private(set) var hasPassword = BackupSecrets.password() != nil

    /// Keychain passkeys go into backups made by hand (after Face ID).
    var includePasskeys: Bool {
        didSet { UserDefaults.standard.set(includePasskeys, forKey: Keys.includePasskeys) }
    }

    /// Passwords saved in Z-Browser go into backups made by hand (after Face ID).
    var includeLogins: Bool {
        didSet { UserDefaults.standard.set(includeLogins, forKey: Keys.includeLogins) }
    }

    private enum Keys {
        static let frequency = "backup.frequency"
        static let folder = "backup.folderBookmark"
        static let folderName = "backup.folderName"
        static let last = "backup.last"
        static let includePasskeys = "backup.includePasskeys"
        static let includeLogins = "backup.includeLogins"
    }

    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var pickerDelegate: BackupPickerDelegate?

    private init() {
        let defaults = UserDefaults.standard
        frequency = defaults.string(forKey: Keys.frequency).flatMap(Frequency.init(rawValue:)) ?? .off
        folderName = defaults.string(forKey: Keys.folderName)
        lastBackup = defaults.object(forKey: Keys.last) as? Date
        includePasskeys = defaults.object(forKey: Keys.includePasskeys) as? Bool ?? true
        includeLogins = defaults.object(forKey: Keys.includeLogins) as? Bool ?? true
    }

    /// At app launch, before it finishes launching (iOS requires that): the
    /// handler for the background wake-ups that run automatic backups.
    nonisolated static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundTaskID, using: .main) { task in
            MainActor.assumeIsolated {
                guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
                BrowserBackup.shared.runInBackground(refresh)
            }
        }
    }

    /// Asks iOS for a wake-up once the next backup is due. iOS decides when
    /// (it learns when the app is used), so this is a chance, not a timer:
    /// opening the app still runs any backup that is due.
    func scheduleBackgroundBackup() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskID)
        guard let interval = frequency.interval, folderName != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskID)
        let due = (lastBackup ?? .distantPast).addingTimeInterval(interval)
        request.earliestBeginDate = max(due, Date().addingTimeInterval(15 * 60))
        try? BGTaskScheduler.shared.submit(request)
    }

    /// A background wake-up: the backup if it's due, then the next wake-up.
    private func runInBackground(_ task: BGAppRefreshTask) {
        let work = Task {
            let ok = await backUpIfDue()
            scheduleBackgroundBackup()
            task.setTaskCompleted(success: ok)
        }
        task.expirationHandler = {
            work.cancel()
        }
    }

    /// At launch: an automatic backup now if one is due, and again whenever
    /// the app comes to the front. iOS has no reliable timer for apps.
    func start() {
        guard observer == nil else { return }
        Self.removeLeftoverExports()
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { BrowserBackup.shared.runIfDue() }
        }
        runIfDue()
        scheduleBackgroundBackup()
    }

    // MARK: - What goes in

    /// Settings that belong in a backup. App keys start lowercase; the ones
    /// iOS and its frameworks write into the app's defaults don't. Caches,
    /// this phone's folders, account state and the VPN stay out.
    nonisolated static func belongs(_ key: String, _ value: Any) -> Bool {
        guard let first = key.unicodeScalars.first, CharacterSet.lowercaseLetters.contains(first) else { return false }
        let lower = key.lowercased()
        let words = ["cache", "pending", "token", "secret", "password", "bookmark"]
        if words.contains(where: lower.contains) { return false }
        let prefixes = [
            "com.apple", "content_blocking_etag_", "content_blocking_modified_", "content_blocking_compiled_",
            "content_blocking_lists_updated_at", "downloads.foldername", "downloads.lastsavefolder",
            "backup.", "whatsnew", "firstlaunchversion", "didrequestreview", "didarmreviewprompt", "earlier",
            "spaces",
            // The locks and the Z-Browser code stay as set on this iPhone:
            // a restored backup (its open part can be edited by anyone who
            // has the file) must not take a lock off.
            "zbrowsercode.", "privatetabs.lock", "contactinfo.locked", "logins.hybridauth",
            // About this iPhone's Keychain and tasks, not settings.
            "logins.tomovecount", "downloads.backgroundtaskpending",
        ]
        if prefixes.contains(where: lower.hasPrefix) { return false }
        if let data = value as? Data, data.count > 256 * 1024 { return false }
        return true
    }

    /// Settings that name an account (an email, a signed-in name) go in the
    /// locked part, not in the open one.
    nonisolated static func isSensitive(_ key: String) -> Bool {
        let lower = key.lowercased()
        return lower.contains("email") || lower.contains("account")
    }

    private static func snapshot(_ defaults: UserDefaults, domain: String, sensitive: Bool) -> [String: BackupValue] {
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        var kept: [String: BackupValue] = [:]
        for (key, value) in stored where belongs(key, value) && isSensitive(key) == sensitive {
            if let value = BackupValue(value) { kept[key] = value }
        }
        return kept
    }

    private static func tabs(private wanted: Bool) -> [BackupFile.Tab] {
        OpenPagesStore.shared.allPages.compactMap { page -> BackupFile.Tab? in
            guard page.model.isPrivate == wanted, let url = page.url,
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
            return BackupFile.Tab(url: url, title: page.model.pageTitle)
        }
    }

    /// The shortest backup password the app takes.
    static let minimumPasswordLength = 8

    /// Sets, changes or removes the backup password. Changing or removing
    /// one asks Face ID or the passcode first, so someone holding the
    /// unlocked phone can't quietly turn the lock off. False when nothing
    /// changed.
    func setPassword(_ password: String?) async -> Bool {
        if let password, password.count < Self.minimumPasswordLength { return false }
        if hasPassword, DeviceOwner.canLock {
            let reason = password == nil
                ? String(localized: "Remove the backup password")
                : String(localized: "Change the backup password")
            guard await DeviceOwner.confirm(reason) else { return false }
        }
        BackupSecrets.setPassword(password)
        hasPassword = password != nil
        return true
    }

    /// [byHand]: an export the reader started, who can answer Face ID. Only
    /// those may carry passkeys and saved passwords; automatic backups run
    /// unattended, so they never do.
    /// Throws when the locked part couldn't be sealed: a backup without it
    /// would quietly leave out what the reader asked to keep.
    func makeBackup(byHand: Bool = false) async throws -> BackupFile {
        var backup = BackupFile(
            createdAt: Date(),
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            settings: Self.snapshot(.standard, domain: Bundle.main.bundleIdentifier ?? "", sensitive: false),
            sharedSettings: Self.snapshot(AppGroup.defaults, domain: AppGroup.id, sensitive: false),
            sitePermissions: (try? Data(contentsOf: SitePermissionStore.defaultFileURL)).flatMap { String(data: $0, encoding: .utf8) },
            tabs: Self.tabs(private: false)
        )
        backup.userScripts = UserScriptStore.shared.backupText()
        backup.webExtensions = WebExtensionStore.shared.backupText()
        guard let password = BackupSecrets.password() else { return backup }
        BrowserHistoryStore.shared.saveNow()
        var vault = BackupVault()
        vault.settings = Self.snapshot(.standard, domain: Bundle.main.bundleIdentifier ?? "", sensitive: true)
        vault.sharedSettings = Self.snapshot(AppGroup.defaults, domain: AppGroup.id, sensitive: true)
        vault.keychain = BackupSecrets.keychainItems()
        vault.cookies = await BackupSecrets.cookies()
        vault.history = try? Data(contentsOf: BrowserHistoryStore.defaultFileURL)
        vault.userScriptValues = UserScriptStore.shared.valuesBackupText()
        vault.userScripts = backup.userScripts
        backup.userScripts = nil
        vault.webExtensions = backup.webExtensions
        backup.webExtensions = nil
        // Private tabs are kept only with "Keep private tabs" on; otherwise
        // they were never meant to outlive the app.
        if PrivateTabsSettings.shared.keepTabs { vault.privateTabs = Self.tabs(private: true) }
        vault.tabs = backup.tabs
        backup.tabs = []
        if byHand { await addCredentials(to: &vault) }
        let sealed = vault
        backup.vault = try await Task.detached(priority: .userInitiated) {
            try SealedVault.seal(sealed, password: password)
        }.value
        return backup
    }

    /// Passkeys and passwords, each by its switch, once Face ID or the
    /// passcode says it's the owner. Refused: the backup goes without them.
    private func addCredentials(to vault: inout BackupVault) async {
        let passkeys = includePasskeys ? PasskeyStore.shared.passkeys.filter { $0.storage == .keychain } : []
        let logins = includeLogins ? LoginStore.shared.logins : []
        let toMove = includeLogins ? LoginStore.toMove.logins : []
        guard !passkeys.isEmpty || !logins.isEmpty || !toMove.isEmpty else { return }
        guard await DeviceOwner.confirm(String(localized: "Add your passkeys and passwords to the backup")) else { return }
        if !passkeys.isEmpty { vault.passkeys = PasskeyStore.shared.backupItems() }
        if !logins.isEmpty { vault.logins = await LoginStore.shared.backupItems() }
        if !toMove.isEmpty { vault.toMove = await LoginStore.toMove.backupItems() }
    }

    nonisolated static func encode(_ backup: BackupFile) throws -> Data {
        try JSONEncoder.backup.encode(backup)
    }

    nonisolated static func decode(_ data: Data) throws -> BackupFile {
        let backup = try JSONDecoder.backup.decode(BackupFile.self, from: data)
        guard backup.format == BackupFile.format else { throw BackupError.notABackup }
        guard backup.version <= BackupFile.currentVersion else { throw BackupError.tooNew }
        return backup
    }

    enum BackupError: LocalizedError {
        case notABackup, tooNew, unreadable, noFolder

        var errorDescription: String? {
            switch self {
            case .notABackup: String(localized: "That file isn\u{2019}t an Iris backup.")
            case .tooNew: String(localized: "That backup comes from a newer Iris. Update the app first.")
            case .unreadable: String(localized: "Couldn\u{2019}t read that file.")
            case .noFolder: String(localized: "The backup folder can\u{2019}t be reached. Pick it again.")
            }
        }
    }

    /// Export files left in the app's temporary folder by an app that was
    /// closed while the save screen was up.
    private static func removeLeftoverExports() {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where backupDate(of: name) != nil {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Backup file names, the current one first. Files from before the
    /// rename keep counting as backups.
    nonisolated static let namePrefixes = ["Iris-backup-", "Z-Browser-backup-"]

    /// The date part of a backup's file name, or nil for any other file.
    nonisolated static func backupDate(of name: String) -> String? {
        guard name.hasSuffix(".json"),
              let prefix = namePrefixes.first(where: { name.hasPrefix($0) })
        else { return nil }
        return String(name.dropFirst(prefix.count))
    }

    nonisolated static func fileName(for date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return "Iris-backup-\(format.string(from: date)).json"
    }

    // MARK: - Export and import by hand

    /// Apple's save screen with a fresh backup file.
    func export(done: @escaping (String?) -> Void) {
        Task {
            do {
                let backup = try await makeBackup(byHand: true)
                await export(backup, done: done)
            } catch {
                done(String(localized: "Couldn\u{2019}t lock the backup, so nothing was saved. Try again."))
            }
        }
    }

    private func export(_ backup: BackupFile, done: @escaping (String?) -> Void) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(Self.fileName(for: backup.createdAt))
        do {
            try Self.encode(backup).write(to: file, options: [.atomic, .completeFileProtection])
        } catch {
            done(String(localized: "Couldn\u{2019}t write the backup."))
            return
        }
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        present(picker) { urls in
            try? FileManager.default.removeItem(at: file)
            done(urls?.isEmpty == false ? "Backup saved." : nil)
        }
    }

    /// Files' picker for a backup file, read and checked; nil when cancelled.
    func pickBackup(done: @escaping (Result<BackupFile, Error>?) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json])
        picker.allowsMultipleSelection = false
        present(picker) { urls in
            guard let url = urls?.first else { done(nil); return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { done(.failure(BackupError.unreadable)); return }
            done(Result { try Self.decode(data) })
        }
    }

    /// Replaces the current settings with the backup's and adds its tabs to
    /// the open ones; with the password, the locked part comes back too. A
    /// wrong password throws before anything changes. The app has to start
    /// again to read the settings.
    func restore(_ backup: BackupFile, password: String?) async throws {
        var vault: BackupVault?
        if let password, let sealed = backup.vault {
            vault = try await Task.detached(priority: .userInitiated) { try sealed.open(password: password) }.value
        }
        let app = Bundle.main.bundleIdentifier ?? ""
        Self.replace(.standard, domain: app, with: backup.settings, sensitive: false)
        Self.replace(AppGroup.defaults, domain: AppGroup.id, with: backup.sharedSettings, sensitive: false)
        // Only a list that reads back: a damaged one would empty the store.
        if let permissions = backup.sitePermissions?.data(using: .utf8),
           (try? JSONDecoder().decode([String: SitePermissionChoice].self, from: permissions)) != nil {
            Self.writeFile(permissions, to: SitePermissionStore.defaultFileURL)
        }
        // Scripts from the open part could have been changed by anyone who
        // had the file: they come back turned off.
        UserScriptStore.shared.restore(scriptsText: backup.userScripts, trusted: false, valuesText: nil)
        WebExtensionStore.shared.restore(backup.webExtensions, trusted: false)
        // The restored "Keep private tabs" decides whether private tabs stay.
        PrivateTabsSettings.shared.keepTabs = UserDefaults.standard.bool(forKey: "privateTabs.keep")
        OpenPagesStore.shared.addRestoredTabs(backup.tabs.map { ($0.url, $0.title) }, isPrivate: false)

        guard let vault else { return }
        Self.replace(.standard, domain: app, with: vault.settings, sensitive: true)
        Self.replace(AppGroup.defaults, domain: AppGroup.id, with: vault.sharedSettings, sensitive: true)
        OpenPagesStore.shared.addRestoredTabs((vault.tabs ?? []).map { ($0.url, $0.title) }, isPrivate: false)
        UserScriptStore.shared.restore(scriptsText: vault.userScripts, trusted: true, valuesText: vault.userScriptValues)
        WebExtensionStore.shared.restore(vault.webExtensions, trusted: true)
        BackupSecrets.restore(vault.keychain)
        // Saved usernames and contact info come back with the Keychain.
        UsernameStore.shared.reload()
        ContactInfoStore.shared.reload()
        await BackupSecrets.restoreCookies(vault.cookies)
        if let history = vault.history, (try? JSONSerialization.jsonObject(with: history)) != nil {
            Self.writeFile(history, to: BrowserHistoryStore.defaultFileURL)
        }
        if PrivateTabsSettings.shared.keepTabs {
            OpenPagesStore.shared.addRestoredTabs(vault.privateTabs.map { ($0.url, $0.title) }, isPrivate: true)
        }
        let passkeys = vault.passkeys ?? []
        let logins = vault.logins ?? []
        let toMove = vault.toMove ?? []
        if !passkeys.isEmpty || !logins.isEmpty || !toMove.isEmpty,
           await DeviceOwner.confirm(String(localized: "Restore the backup\u{2019}s passkeys and passwords")) {
            PasskeyStore.shared.restore(passkeys)
            LoginStore.shared.restore(logins)
            LoginStore.toMove.restore(toMove)
        }
    }

    private static func writeFile(_ data: Data, to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Settings that belong in a backup go; the backup's come in. The open
    /// and the locked part each replace only their own keys.
    private static func replace(_ defaults: UserDefaults, domain: String, with values: [String: BackupValue], sensitive: Bool) {
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        for (key, value) in stored where belongs(key, value) && isSensitive(key) == sensitive && values[key] == nil {
            defaults.removeObject(forKey: key)
        }
        for (key, value) in values where belongs(key, value.plist) && isSensitive(key) == sensitive {
            defaults.set(value.plist, forKey: key)
        }
    }

    // MARK: - Automatic

    func chooseFolder(done: @escaping (String?) -> Void) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        present(picker) { [weak self] urls in
            guard let self, let folder = urls?.first else { done(nil); return }
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            guard let bookmark = try? folder.bookmarkData() else {
                done(String(localized: "Couldn\u{2019}t keep access to that folder. Try another one."))
                return
            }
            UserDefaults.standard.set(bookmark, forKey: Keys.folder)
            UserDefaults.standard.set(folder.lastPathComponent, forKey: Keys.folderName)
            self.folderName = folder.lastPathComponent
            self.problem = nil
            done(nil)
            self.runIfDue()
            self.scheduleBackgroundBackup()
        }
    }

    /// A backup into the folder when the last one is older than the chosen
    /// interval.
    func runIfDue() {
        Task { await backUpIfDue() }
    }

    /// The automatic backup, when the last one is older than the interval.
    /// True when nothing was due or the backup was written.
    @discardableResult
    private func backUpIfDue() async -> Bool {
        guard let interval = frequency.interval, folderName != nil, !isRunning else { return true }
        if let lastBackup, Date().timeIntervalSince(lastBackup) < interval { return true }
        return await backUp()
    }

    func backUpNow() {
        Task { await backUp() }
    }

    /// Writes a backup into the folder now. True when it was written.
    @discardableResult
    private func backUp() async -> Bool {
        guard !isRunning else { return false }
        guard let folder = resolveFolder() else {
            problem = BackupError.noFolder.errorDescription
            return false
        }
        isRunning = true
        let backup: BackupFile
        do {
            backup = try await makeBackup()
        } catch {
            isRunning = false
            problem = String(localized: "Couldn\u{2019}t lock the backup, so it wasn\u{2019}t written.")
            return false
        }
        let error = await Task.detached(priority: .utility) { Self.write(backup, into: folder) }.value
        isRunning = false
        if let error {
            problem = error
            return false
        }
        problem = nil
        lastBackup = backup.createdAt
        UserDefaults.standard.set(backup.createdAt, forKey: Keys.last)
        scheduleBackgroundBackup()
        return true
    }

    private func resolveFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Keys.folder) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: Keys.folder) }
        }
        return url
    }

    /// Writes today's file (replacing one from earlier today) and keeps the
    /// newest few. The reason it failed, or nil.
    private nonisolated static func write(_ backup: BackupFile, into folder: URL) -> String? {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        guard let data = try? encode(backup) else { return "Couldn\u{2019}t write the backup." }
        let file = folder.appendingPathComponent(fileName(for: backup.createdAt))
        var coordinationError: NSError?
        var written = false
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { target in
            written = (try? data.write(to: target, options: .atomic)) != nil
        }
        guard written else {
            return String(localized: "Couldn\u{2019}t write to \u{201C}\(folder.lastPathComponent)\u{201D}. Pick the folder again.")
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let backups = names
            .filter { backupDate(of: $0) != nil }
            // Newest first by date, whichever name the file has.
            .sorted { (backupDate(of: $0) ?? "") > (backupDate(of: $1) ?? "") }
        for old in backups.dropFirst(keptBackups) {
            let url = folder.appendingPathComponent(old)
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: nil) { target in
                try? FileManager.default.removeItem(at: target)
            }
        }
        return nil
    }

    // MARK: - Pickers

    private func present(_ picker: UIDocumentPickerViewController, answer: @escaping ([URL]?) -> Void) {
        guard let presenter = BrowserDownloads.topViewController() else { answer(nil); return }
        let delegate = BackupPickerDelegate { [weak self] urls in
            self?.pickerDelegate = nil
            answer(urls)
        }
        pickerDelegate = delegate
        picker.delegate = delegate
        presenter.present(picker, animated: true)
    }
}

/// A picker's answer, handed back once: the chosen URLs, or nil on cancel.
@MainActor
private final class BackupPickerDelegate: NSObject, UIDocumentPickerDelegate {
    private var answer: (([URL]?) -> Void)?

    init(answer: @escaping ([URL]?) -> Void) { self.answer = answer }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        answer?(urls)
        answer = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        answer?(nil)
        answer = nil
    }
}
