import AuthenticationServices
import UIKit

/// Moves logins to another password app with Credential Exchange (iOS 26):
/// iOS shows the apps that can take them, the reader picks one, and the
/// logins go straight there, encrypted by iOS, never as a file.
@available(iOS 26.0, *)
@MainActor
enum CredentialExport {
    enum Failure: LocalizedError {
        case noWindow
        case nothingToMove

        var errorDescription: String? {
            switch self {
            case .noWindow: String(localized: "Iris couldn\u{2019}t open the export.")
            case .nothingToMove: String(localized: "These logins have no password to move.")
            }
        }
    }

    /// Hands [logins] from [store] to the app the reader picks; the number
    /// handed over. Throws when the reader cancels or no app can take them.
    static func export(_ logins: [SavedLogin], from store: LoginStore) async throws -> Int {
        let passwords = await store.passwords(for: logins)
        let items = zip(logins, passwords).compactMap { login, password -> ASImportableItem? in
            guard let password, !password.isEmpty else { return nil }
            return item(login, password: password)
        }
        guard !items.isEmpty else { throw Failure.nothingToMove }
        guard let window = keyWindow else { throw Failure.noWindow }

        let manager = ASCredentialExportManager(presentationAnchor: window)
        let options = try await manager.requestExport()
        let account = ASImportableAccount(
            id: randomID(),
            userName: "",
            email: "",
            collections: [],
            items: items
        )
        try await manager.exportCredentials(ASExportedCredentialData(
            accounts: [account],
            formatVersion: options.formatVersion,
            exporterRelyingPartyIdentifier: "leo9481.github.io",
            exporterDisplayName: "Iris",
            timestamp: .now
        ))
        return items.count
    }

    private static func item(_ login: SavedLogin, password: String) -> ASImportableItem {
        let url = URL(string: "https://" + login.host)
        return ASImportableItem(
            id: randomID(),
            created: login.createdAt ?? .now,
            lastModified: .now,
            title: login.site,
            subtitle: login.username.isEmpty ? nil : login.username,
            scope: url.map { ASImportableCredentialScope(urls: [$0]) },
            credentials: [.basicAuthentication(ASImportableCredential.BasicAuthentication(
                userName: ASImportableEditableField(id: nil, fieldType: .string, value: login.username),
                password: ASImportableEditableField(id: nil, fieldType: .concealedString, value: password)
            ))]
        )
    }

    private static func randomID() -> Data {
        withUnsafeBytes(of: UUID().uuid) { Data($0) }
    }

    private static var keyWindow: UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }
}
