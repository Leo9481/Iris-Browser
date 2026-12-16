import AuthenticationServices
import SwiftUI

/// Z-Browser's AutoFill extension. iOS lets an app hand logins to another
/// password app (Credential Exchange) only when it has one of these, so this
/// is mostly what makes "To move" in Settings → Autofill work.
///
/// Z-Browser fills its own logins inside the app, so when iOS opens this
/// from the Passwords key, it says where to find them and closes.
final class CredentialProviderViewController: ASCredentialProviderViewController {
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        showInfo()
    }

    override func prepareInterfaceForExtensionConfiguration() {
        showInfo()
    }

    private func showInfo() {
        let host = UIHostingController(rootView: InfoView { [weak self] in self?.cancel() })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func cancel() {
        extensionContext.cancelRequest(withError: ASExtensionError(.userCanceled))
    }
}

private struct InfoView: View {
    let close: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Image(systemName: "person.badge.key")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Iris fills its logins itself")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("Open a sign-in page in Iris and use the suggestion above the keyboard. Settings \u{2192} Autofill there moves logins to another password app.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: close)
                }
            }
        }
    }
}
