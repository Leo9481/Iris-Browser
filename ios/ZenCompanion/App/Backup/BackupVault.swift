import CommonCrypto
import CryptoKit
import Foundation
import Security
import WebKit

/// The part of a backup that is locked with the backup password: sign-ins
/// and other Keychain items (Firefox Account, Send Tab, Raindrop, the VPN
/// configs), website logins (cookies), history, private tabs and the
/// settings that name an account. A backup whose password is forgotten still
/// restores everything else.
struct BackupVault: Codable {
    struct KeychainItem: Codable {
        let service: String
        let account: String
        let data: Data
    }

    var settings: [String: BackupValue] = [:]
    var sharedSettings: [String: BackupValue] = [:]
    var keychain: [KeychainItem] = []
    /// Each cookie's properties, keyed by `HTTPCookiePropertyKey`.
    var cookies: [[String: BackupValue]] = []
    /// The browsing history file.
    var history: Data?
    var privateTabs: [BackupFile.Tab] = []
    /// Open normal tabs: here rather than in the open part whenever there is
    /// a password, since an address can carry a sign-in link. Optional:
    /// older backups kept them in the open part.
    var tabs: [BackupFile.Tab]?
    /// Keychain passkeys with their keys, when the backup was made by hand
    /// with "Include passkeys" on. Optional: older backups have none.
    var passkeys: [PasskeyBackupItem]?
    /// Passwords saved in Z-Browser, on the same terms.
    var logins: [SavedLoginBackupItem]?
    /// Logins kept to move to another password app, on the same terms.
    var toMove: [SavedLoginBackupItem]?
    /// The values userscripts saved (`GM_setValue`), as JSON text: they may
    /// hold a script's keys or tokens. Optional: older backups have none.
    var userScriptValues: String?
    /// The installed userscripts, as JSON text: sealed, so a script can't be
    /// slipped into the backup without the password.
    var userScripts: String?
    /// The installed browser extensions, as JSON text: sealed for the same
    /// reason as the userscripts.
    var webExtensions: String?

    var isEmpty: Bool {
        settings.isEmpty && sharedSettings.isEmpty && keychain.isEmpty && cookies.isEmpty
            && history == nil && privateTabs.isEmpty && (tabs ?? []).isEmpty
            && (passkeys ?? []).isEmpty && (logins ?? []).isEmpty
            && (toMove ?? []).isEmpty && userScriptValues == nil && userScripts == nil
            && webExtensions == nil
    }
}

/// The vault, encrypted: AES-GCM with a key made from the password by
/// PBKDF2-SHA256 and a random salt.
struct SealedVault: Codable {
    var kdf = "pbkdf2-sha256"
    var rounds: Int
    var salt: Data
    /// Nonce, ciphertext and tag, as AES.GCM's combined form.
    var box: Data

    static let rounds = 310_000
    /// What a backup may ask for: fewer is too weak to be one of ours, more
    /// would keep the phone busy for minutes (a damaged or crafted file).
    static let acceptedRounds = 100_000...2_000_000

    enum Problem: LocalizedError {
        case wrongPassword, unknownFormat, noRandomness

        var errorDescription: String? {
            switch self {
            case .wrongPassword: String(localized: "Wrong password. Nothing was changed.")
            case .unknownFormat: String(localized: "This backup\u{2019}s locked part uses a format this version can\u{2019}t read.")
            case .noRandomness: String(localized: "Couldn\u{2019}t lock the backup. Try again.")
            }
        }
    }

    static func seal(_ vault: BackupVault, password: String) throws -> SealedVault {
        var salt = Data(count: 16)
        let random = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard random == errSecSuccess else { throw Problem.noRandomness }
        let key = try deriveKey(password, salt: salt, rounds: rounds)
        var plain = try JSONEncoder.backup.encode(vault)
        defer { plain.resetBytes(in: 0..<plain.count) }
        guard let box = try AES.GCM.seal(plain, using: key).combined else { throw Problem.unknownFormat }
        return SealedVault(rounds: rounds, salt: salt, box: box)
    }

    func open(password: String) throws -> BackupVault {
        guard kdf == "pbkdf2-sha256", Self.acceptedRounds.contains(rounds), salt.count >= 16 else {
            throw Problem.unknownFormat
        }
        let key = try Self.deriveKey(password, salt: salt, rounds: rounds)
        guard let sealed = try? AES.GCM.SealedBox(combined: box),
              var plain = try? AES.GCM.open(sealed, using: key) else { throw Problem.wrongPassword }
        defer { plain.resetBytes(in: 0..<plain.count) }
        return try JSONDecoder.backup.decode(BackupVault.self, from: plain)
    }

    private static func deriveKey(_ password: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        guard acceptedRounds.contains(rounds) else { throw Problem.unknownFormat }
        var key = Data(count: 32)
        defer { key.resetBytes(in: 0..<key.count) }
        let length = password.utf8.count
        let status = key.withUnsafeMutableBytes { keyBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    password, length,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(rounds),
                    keyBytes.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        guard status == kCCSuccess else { throw Problem.unknownFormat }
        return SymmetricKey(data: key)
    }
}

extension JSONEncoder {
    static var backup: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    static var backup: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Reading and writing what goes in the vault.
enum BackupSecrets {
    /// Where the backup password itself is kept; never put in a backup.
    static let passwordService = "io.github.leo9481.zenbrowser.backup"

    // MARK: Keychain

    /// Passkeys go in only by their own switch, after Face ID: never in the
    /// general sweep.
    static func isSweptAlong(_ service: String) -> Bool {
        // Private sign-ins stay on this iPhone, like the private tabs.
        // The Z-Browser code and the passwords' fingerprint key belong to
        // this iPhone: a backup that brought them back could set someone
        // else's code, or make every saved password look changed.
        service != passwordService && !service.hasPrefix(PasskeyStore.recordService)
            && service != PrivateSignIns.service
            && service != ZBrowserCode.Keychain.service
            && service != LoginStore.fingerprintService
            && service != LoginStore.notesService
    }

    /// Every password item the app keeps, but the backup password and the
    /// passkeys.
    static func keychainItems() -> [BackupVault.KeychainItem] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let service = item[kSecAttrService as String] as? String,
                  isSweptAlong(service),
                  let data = item[kSecValueData as String] as? Data else { return nil }
            return BackupVault.KeychainItem(
                service: service,
                account: item[kSecAttrAccount as String] as? String ?? "",
                data: data
            )
        }
    }

    static func restore(_ items: [BackupVault.KeychainItem]) {
        for item in items where isSweptAlong(item.service) {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: item.service,
                kSecAttrAccount as String: item.account,
            ]
            SecItemDelete(base as CFDictionary)
            var entry = base
            entry[kSecValueData as String] = item.data
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(entry as CFDictionary, nil)
        }
    }

    // MARK: Backup password

    private static var passwordQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: passwordService,
            kSecAttrAccount as String: "password",
        ]
    }

    static func password() -> String? {
        var query = passwordQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func setPassword(_ password: String?) {
        SecItemDelete(passwordQuery as CFDictionary)
        guard let password, let data = password.data(using: .utf8) else { return }
        var entry = passwordQuery
        entry[kSecValueData as String] = data
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(entry as CFDictionary, nil)
    }

    // MARK: Cookies

    @MainActor
    static func cookies() async -> [[String: BackupValue]] {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.compactMap { cookie in
            guard let properties = cookie.properties else { return nil }
            var kept: [String: BackupValue] = [:]
            for (key, value) in properties {
                if let value = BackupValue(value) { kept[key.rawValue] = value }
            }
            return kept
        }
    }

    @MainActor
    static func restoreCookies(_ cookies: [[String: BackupValue]]) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for properties in cookies {
            var raw: [HTTPCookiePropertyKey: Any] = [:]
            for (key, value) in properties { raw[HTTPCookiePropertyKey(key)] = value.plist }
            if let cookie = HTTPCookie(properties: raw) { await store.setCookie(cookie) }
        }
    }
}
