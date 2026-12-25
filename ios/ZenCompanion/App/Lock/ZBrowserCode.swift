import CommonCrypto
import Foundation
import LocalAuthentication
import Observation
import Security

/// A code of Z-Browser's own, asked instead of the iPhone's passcode by every
/// lock in the app: private tabs, passkeys, saved passwords, contact info and
/// the locked part of backups. Someone who knows the iPhone's code still
/// can't open them.
///
/// With "Use Face ID with the code" on, Face ID (or Touch ID) is tried
/// first and the code is asked only when it fails. The code is kept as a
/// salted PBKDF2 hash in the Keychain, on this device only. After 5 wrong
/// codes each further try waits longer: 1, 5, 15, then 60 minutes.
@MainActor
@Observable
final class ZBrowserCode {
    static let shared = ZBrowserCode()

    /// Digits in a code.
    nonisolated static let length = 6

    /// Never in a backup (`BackupSecrets.isSweptAlong`).
    enum Keychain {
        static let service = "io.github.leo9481.zenbrowser.code"
        static let hash = "hash"
        static let attempts = "attempts"
    }

    private static let faceIDKey = "zbrowserCode.faceID"
    /// Wrong codes, also kept outside the Keychain: not a secret, and there
    /// in case a Keychain write fails.
    private static let attemptsCopyKey = "zbrowserCode.attempts"

    /// More failures, and the later wait.
    nonisolated static func stricter(_ a: Attempts, _ b: Attempts) -> Attempts {
        var result = a.failures >= b.failures ? a : b
        switch (a.waitUntil, b.waitUntil) {
        case let (x?, y?): result.waitUntil = max(x, y)
        case let (x?, nil): result.waitUntil = x
        case let (nil, y?): result.waitUntil = y
        case (nil, nil): result.waitUntil = nil
        }
        return result
    }
    private static let rounds: UInt32 = 200_000

    /// Whether a code is set, and so asked by the locks.
    private(set) var isSet: Bool

    /// Face ID (or Touch ID) first, the code when it fails.
    var usesFaceID: Bool {
        didSet { UserDefaults.standard.set(usesFaceID, forKey: Self.faceIDKey) }
    }

    /// Wrong codes in a row, and until when the next try must wait.
    private(set) var attempts: Attempts

    struct Attempts: Codable, Equatable {
        var failures = 0
        var waitUntil: Date?
    }

    private init() {
        isSet = CredentialKeychain.get(service: Keychain.service, account: Keychain.hash) != nil
        usesFaceID = UserDefaults.standard.object(forKey: Self.faceIDKey) as? Bool ?? true
        // The stricter of the Keychain's count and the copy kept beside it,
        // so a write that failed doesn't reset the wait at the next launch.
        let stored = CredentialKeychain.get(service: Keychain.service, account: Keychain.attempts)
            .flatMap { try? JSONDecoder().decode(Attempts.self, from: $0) } ?? Attempts()
        let copy = UserDefaults.standard.data(forKey: Self.attemptsCopyKey)
            .flatMap { try? JSONDecoder().decode(Attempts.self, from: $0) } ?? Attempts()
        attempts = Self.stricter(stored, copy)
    }

    // MARK: Face ID

    /// The kind of face or finger reading this device has, if any is set up.
    static var biometry: LABiometryType {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return .none }
        return context.biometryType
    }

    // MARK: Asking

    /// Asks for the owner with [reason]: Face ID first when that's on, then
    /// the code. False when cancelled.
    func confirm(_ reason: String) async -> Bool {
        await confirmWithContext(reason).confirmed
    }

    /// As `confirm`, also giving the context Face ID was read with, if it
    /// was: a Secure Enclave key takes it, so it doesn't ask again.
    func confirmWithContext(_ reason: String) async -> (confirmed: Bool, faceID: LAContext?) {
        if usesFaceID, Self.biometry != .none {
            let context = LAContext()
            context.localizedFallbackTitle = String(localized: "Use Iris code")
            do {
                if try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) {
                    return (true, context)
                }
            } catch let error as LAError where [.userCancel, .systemCancel, .appCancel].contains(error.code) {
                return (false, nil)
            } catch {
                // Not recognised, too many tries, or "Use Z-Browser code":
                // the code instead.
            }
        }
        return (await ZBrowserCodePrompt.ask(reason: reason), nil)
    }

    // MARK: Checking

    enum Check: Equatable {
        case right
        /// Wrong; how many more tries before having to wait.
        case wrong(triesBeforeWait: Int)
        /// Too many wrong codes: try again after this.
        case wait(until: Date)
    }

    /// How long the next try waits, if it must.
    func waitUntil(now: Date = Date()) -> Date? {
        guard let until = attempts.waitUntil, until > now else { return nil }
        return until
    }

    /// Checks [code]. The slow hash runs off the main thread.
    func check(_ code: String, now: Date = Date()) async -> Check {
        if let until = waitUntil(now: now) { return .wait(until: until) }
        guard let stored = CredentialKeychain.get(service: Keychain.service, account: Keychain.hash),
              let record = try? JSONDecoder().decode(Record.self, from: stored) else {
            return .wrong(triesBeforeWait: 0)
        }
        let salt = record.salt
        let rounds = record.rounds
        let hash = await Task.detached(priority: .userInitiated) {
            Self.derive(code, salt: salt, rounds: rounds)
        }.value
        if let hash, Self.constantTimeEqual(hash, record.hash) {
            setAttempts(Attempts())
            return .right
        }
        var next = attempts
        next.failures += 1
        let wait = Self.wait(afterFailures: next.failures)
        next.waitUntil = wait.map { now.addingTimeInterval($0) }
        setAttempts(next)
        if let until = next.waitUntil { return .wait(until: until) }
        return .wrong(triesBeforeWait: max(0, Self.freeTries - next.failures))
    }

    /// Wrong codes allowed before the waits start.
    nonisolated static let freeTries = 5

    /// The wait after [failures] wrong codes in a row, if any.
    nonisolated static func wait(afterFailures failures: Int) -> TimeInterval? {
        guard failures >= freeTries else { return nil }
        let minutes: [Double] = [1, 5, 15, 60]
        return minutes[min(failures - freeTries, minutes.count - 1)] * 60
    }

    // MARK: Changing

    /// Sets [code] as the code, replacing any other.
    @discardableResult
    func set(_ code: String) async -> Bool {
        guard Self.isValid(code) else { return false }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { return false }
        let fixedSalt = salt
        let rounds = Self.rounds
        let derived = await Task.detached(priority: .userInitiated) {
            Self.derive(code, salt: fixedSalt, rounds: rounds)
        }.value
        guard let hash = derived,
              let data = try? JSONEncoder().encode(Record(salt: fixedSalt, hash: hash, rounds: rounds)),
              CredentialKeychain.set(
                  data, service: Keychain.service, account: Keychain.hash,
                  accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
              )
        else { return false }
        setAttempts(Attempts())
        isSet = true
        return true
    }

    /// Turns the code off: the locks go back to Face ID and the iPhone's
    /// passcode.
    func remove() {
        CredentialKeychain.delete(service: Keychain.service)
        UserDefaults.standard.removeObject(forKey: Self.attemptsCopyKey)
        attempts = Attempts()
        isSet = false
    }

    /// For a forgotten code: erases everything the code locked (saved
    /// passwords, passkeys, contact info and private tabs) and turns the
    /// code off. The iPhone's passcode can't stand in for it, or anyone who
    /// knows that code would get in.
    func eraseLockedDataAndRemove() {
        LoginStore.shared.deleteAll()
        LoginStore.toMove.deleteAll()
        let passkeys = PasskeyStore.shared
        for passkey in passkeys.passkeys { passkeys.delete(passkey) }
        ContactInfoStore.shared.erase()
        CredentialSettings.shared.contactLocked = false
        OpenPagesStore.shared.closeAllPrivatePages()
        PrivateTabsSettings.shared.lock()
        remove()
    }

    private func setAttempts(_ value: Attempts) {
        attempts = value
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: Self.attemptsCopyKey)
            _ = CredentialKeychain.set(
                data, service: Keychain.service, account: Keychain.attempts,
                accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            )
        }
    }

    // MARK: Hashing

    private struct Record: Codable {
        let salt: Data
        let hash: Data
        let rounds: UInt32
    }

    /// PBKDF2-SHA256 of [code].
    nonisolated static func derive(_ code: String, salt: Data, rounds: UInt32) -> Data? {
        let password = Array(code.utf8).map { Int8(bitPattern: $0) }
        var out = Data(count: 32)
        let status = out.withUnsafeMutableBytes { outBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    password, password.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                    outBytes.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        return Int(status) == kCCSuccess ? out : nil
    }

    nonisolated static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Whether [code] has the right form: exactly six digits.
    nonisolated static func isValid(_ code: String) -> Bool {
        code.count == length && code.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
