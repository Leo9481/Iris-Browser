import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Autofill

/// Passkeys, saved passwords and contact info: what Z-Browser keeps to sign
/// in and fill forms, and how it's protected.
struct AutofillSettingsPage: View {
    let scheme: ColorScheme

    @Bindable private var settings = CredentialSettings.shared
    private var passkeys: PasskeyStore { .shared }
    private var logins: LoginStore { .shared }
    private var toMove: LoginStore { .toMove }
    private var usernames: UsernameStore { .shared }

    var body: some View {
        SettingsSubpage(title: "Autofill", scheme: scheme) {
            if !DeviceOwner.hasPasscode {
                if ZBrowserCode.shared.isSet {
                    Label("This iPhone has no passcode: saved passwords are locked by the Iris code alone, and passkeys are off. Set a passcode for both.", systemImage: "exclamationmark.triangle")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Label("This iPhone has no passcode. Set an Iris code to keep saved passwords; passkeys need a passcode.", systemImage: "exclamationmark.triangle")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    NavigationLink {
                        ZBrowserCodeSettingsPage(scheme: scheme)
                    } label: {
                        SettingsRow(title: "Set an Iris code", systemImage: "lock.rectangle", scheme: scheme) {
                            SettingsChevron(scheme: scheme)
                        }
                    }
                    .buttonStyle(PressedButtonStyle())
                    .liftCard(scheme)
                }
            }

            passkeySection
            passwordSection
            contactSection
        }
    }

    // MARK: Passkeys

    private var passkeySection: some View {
        SettingsSection(title: "Passkeys", scheme: scheme) {
            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "Use Iris passkeys",
                    systemImage: "person.badge.key",
                    scheme: scheme,
                    subtitle: "Sites can save and use passkeys here",
                    isOn: $settings.passkeysEnabled
                )
                .settingsAnchor("use_passkeys")
                if settings.passkeysEnabled {
                    SettingsHairline(scheme: scheme)
                    SettingsRow(title: "Store new passkeys in", systemImage: "internaldrive", scheme: scheme) {
                        Menu {
                            ForEach(PasskeyStorage.allCases) { storage in
                                Button {
                                    settings.passkeyStorage = storage
                                } label: {
                                    if settings.passkeyStorage == storage {
                                        Label(storage.title, systemImage: "checkmark")
                                    } else {
                                        Text(storage.title)
                                    }
                                }
                            }
                        } label: {
                            SettingsMenuValue(text: settings.passkeyStorage.title, scheme: scheme)
                        }
                    }
                    .settingsAnchor("passkey_storage")
                }
                SettingsHairline(scheme: scheme)
                NavigationLink {
                    PasskeyListPage(scheme: scheme)
                } label: {
                    SettingsRow(title: "Saved passkeys", systemImage: "key", scheme: scheme) {
                        countAndChevron(passkeys.passkeys.count)
                    }
                    .settingsAnchor("saved_passkeys")
                }
                .buttonStyle(PressedButtonStyle())
            }
            .liftCard(scheme)

            VStack(alignment: .leading, spacing: 10) {
                note(
                    title: "Secure Enclave",
                    text: "The key is made inside the iPhone\u{2019}s security chip and can never leave it: not to Iris, a backup or another phone. The chip itself asks for Face ID or the passcode on every use. A new phone needs new passkeys."
                )
                note(
                    title: "Keychain",
                    text: "The key is encrypted by iOS on this iPhone and read only after Face ID or the passcode. It can go into a password-protected backup made by hand, so it moves with you."
                )
                note(
                    title: "Both",
                    text: "Kept on this iPhone only, never in iCloud, and erased if the passcode is removed. A site gets only its own passkeys, checked against the address Iris loaded, so look-alike sites get nothing. Nothing leaves the phone but the signed answer to the site that asked."
                )
                note(
                    title: "Why Iris keeps its own",
                    text: "iOS lets only browsers Apple approved use the passkeys in Apple Passwords or Proton Pass, and a sideloaded app can\u{2019}t be one. Add an Iris passkey in each account\u{2019}s security settings; your other passkeys keep working elsewhere."
                )
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: Passwords

    private var passwordSection: some View {
        SettingsSection(title: "Passwords", scheme: scheme) {
            VStack(spacing: 0) {
                SettingsRow(
                    title: "Sign-ins",
                    systemImage: "key.fill",
                    scheme: scheme,
                    subtitle: modeSubtitle
                ) {
                    Menu {
                        ForEach(LoginMode.allCases) { mode in
                            Button {
                                settings.loginMode = mode
                            } label: {
                                if settings.loginMode == mode {
                                    Label(mode.title, systemImage: "checkmark")
                                } else {
                                    Text(mode.title)
                                }
                            }
                        }
                    } label: {
                        SettingsMenuValue(text: settings.loginMode.title, scheme: scheme)
                    }
                }
                .settingsAnchor("sign_in_mode")
                if settings.loginMode == .hybrid {
                    SettingsHairline(scheme: scheme)
                    SettingsToggleRow(
                        title: "Copy the site\u{2019}s name",
                        systemImage: "doc.on.doc",
                        scheme: scheme,
                        subtitle: "For the search in Apple Passwords",
                        isOn: $settings.copySiteName
                    )
                    .settingsAnchor("copy_site_name")
                }
                SettingsHairline(scheme: scheme)
                NavigationLink {
                    UsernameListPage(scheme: scheme)
                } label: {
                    SettingsRow(title: "Saved usernames", systemImage: "person.crop.circle", scheme: scheme) {
                        countAndChevron(usernames.usernames.count)
                    }
                    .settingsAnchor("saved_usernames")
                }
                .buttonStyle(PressedButtonStyle())
                SettingsHairline(scheme: scheme)
                NavigationLink {
                    LoginListPage(scheme: scheme)
                } label: {
                    SettingsRow(title: "Saved passwords", systemImage: "list.bullet.rectangle", scheme: scheme) {
                        countAndChevron(logins.logins.count)
                    }
                    .settingsAnchor("saved_passwords")
                }
                .buttonStyle(PressedButtonStyle())
                if settings.loginMode == .hybrid || !toMove.logins.isEmpty {
                    SettingsHairline(scheme: scheme)
                    NavigationLink {
                        ToMovePage(scheme: scheme)
                    } label: {
                        SettingsRow(
                            title: "To move",
                            systemImage: "tray.and.arrow.up",
                            scheme: scheme,
                            subtitle: "Logins kept for another password app"
                        ) {
                            countAndChevron(toMove.logins.count)
                        }
                        .settingsAnchor("logins_to_move")
                    }
                    .buttonStyle(PressedButtonStyle())
                }
            }
            .liftCard(scheme)

            VStack(alignment: .leading, spacing: 10) {
                note(
                    title: "Hybrid",
                    text: "Iris keeps only usernames. It fills the username and copies the site\u{2019}s name, so you can paste it in the Passwords search for the password. New sign-ins can wait in To move until you move them to Apple Passwords."
                )
                note(
                    title: "Full",
                    text: "Iris keeps the password too, in this iPhone\u{2019}s Keychain, never synced, and fills it only after Face ID or the passcode."
                )
                note(
                    title: nil,
                    text: "Each mode keeps its own list, so switching loses nothing. Off: Iris never asks to save. The Passwords key above the keyboard still opens Apple Passwords or Proton Pass either way."
                )
            }
            .padding(.horizontal, 4)
        }
    }

    private var modeSubtitle: LocalizedStringKey {
        switch settings.loginMode {
        case .off: "Iris never asks to save"
        case .hybrid: "Usernames here, passwords in Apple Passwords"
        case .full: "Usernames and passwords here"
        }
    }

    // MARK: Contact info

    private var contactSection: some View {
        SettingsSection(title: "Contact info", scheme: scheme) {
            NavigationLink {
                ContactInfoPage(scheme: scheme)
            } label: {
                SettingsRow(
                    title: "Name, phone and address",
                    systemImage: "person.text.rectangle",
                    scheme: scheme,
                    subtitle: !settings.contactLocked ? nil
                        : ZBrowserCode.shared.isSet ? "Locked with the Iris code" : "Locked with Face ID"
                ) {
                    SettingsChevron(scheme: scheme)
                }
                .settingsAnchor("contact_info")
            }
            .buttonStyle(PressedButtonStyle())
            .liftCard(scheme)
        }
    }

    // MARK: Pieces

    private func countAndChevron(_ count: Int) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: count.formatted())
                .zenFont(15, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.45))
            SettingsChevron(scheme: scheme)
        }
    }

    private func note(title: LocalizedStringKey?, text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
                    .zenFont(13, weight: .semibold, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
            }
            Text(text)
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Locked content

/// Shows [content] only after Face ID or the passcode, and hides it again
/// when the app goes to the background.
private struct UnlockGate<Content: View>: View {
    let scheme: ColorScheme
    let reason: String
    var required = true
    @ViewBuilder var content: Content

    @State private var unlocked = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if unlocked || !required {
                content
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                    Button {
                        Task { await unlock() }
                    } label: {
                        Text("Unlock")
                            .zenFont(16, weight: .semibold, design: .rounded)
                            .padding(.horizontal, 28)
                            .frame(height: 46)
                            .liftCard(scheme)
                    }
                    .buttonStyle(PressedButtonStyle())
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            }
        }
        .task {
            if required && !unlocked { await unlock() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { unlocked = false }
        }
    }

    private func unlock() async {
        unlocked = await DeviceOwner.confirm(reason)
    }
}

// MARK: - Passkeys

private struct PasskeyListPage: View {
    let scheme: ColorScheme

    private var store: PasskeyStore { .shared }
    @State private var deleting: Passkey?

    var body: some View {
        SettingsSubpage(title: "Saved passkeys", scheme: scheme) {
            UnlockGate(scheme: scheme, reason: String(localized: "Show your passkeys")) {
                if store.passkeys.isEmpty {
                    Text("No passkeys yet. When a site offers to create one, Iris saves it here.")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.passkeys) { passkey in
                            if passkey.id != store.passkeys.first?.id { SettingsHairline(scheme: scheme) }
                            row(passkey)
                        }
                    }
                    .liftCard(scheme)

                    Text("\u{2009}Chip: Secure Enclave, can\u{2019}t be backed up. Key: Keychain, goes into backups made by hand.")
                        .zenFont(12, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .confirmationDialog(
            "Delete this passkey?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { passkey in
            Button("Delete passkey", role: .destructive) { store.delete(passkey) }
            Button("common.cancel", role: .cancel) {}
        } message: { passkey in
            Text("You won\u{2019}t be able to sign in to \(passkey.rpID) with it. Remove it from the account\u{2019}s security settings too.")
        }
    }

    private func row(_ passkey: Passkey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: passkey.storage == .secureEnclave ? "cpu" : "key")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                .frame(width: 20)
                .accessibilityLabel(passkey.storage.title)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: passkey.rpID)
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                Text(verbatim: passkey.accountName + " \u{00B7} " + passkey.createdAt.formatted(date: .abbreviated, time: .omitted))
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button {
                deleting = passkey
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(PressedButtonStyle())
            .accessibilityLabel("Delete passkey")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 62)
    }
}

// MARK: - Passwords

private struct LoginListPage: View {
    let scheme: ColorScheme

    private var store: LoginStore { .shared }
    @State private var search = ""
    @State private var adding = false

    private var shown: [SavedLogin] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return store.logins }
        return store.logins.filter { $0.host.contains(query) || $0.username.lowercased().contains(query) }
    }

    var body: some View {
        SettingsSubpage(title: "Saved passwords", scheme: scheme) {
            UnlockGate(scheme: scheme, reason: String(localized: "Show your saved passwords")) {
                if store.logins.isEmpty {
                    Text("No saved passwords. With Sign-ins set to Full, Iris offers to save one when you sign in.")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ImportLoginsButton(store: store, scheme: scheme)
                } else {
                    TextField("Search", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .zenFont(16, design: .rounded)
                        .padding(.horizontal, 16)
                        .frame(height: 46)
                        .liftCard(scheme)

                    VStack(spacing: 0) {
                        ForEach(shown) { login in
                            if login.id != shown.first?.id { SettingsHairline(scheme: scheme) }
                            NavigationLink {
                                LoginDetailPage(login: login, scheme: scheme)
                            } label: {
                                SettingsRow(
                                    title: LocalizedStringKey(stringLiteral: login.host),
                                    systemImage: "globe",
                                    scheme: scheme,
                                    subtitle: LocalizedStringKey(stringLiteral: login.displayName)
                                ) {
                                    SettingsChevron(scheme: scheme)
                                }
                            }
                            .buttonStyle(PressedButtonStyle())
                        }
                    }
                    .liftCard(scheme)

                    ImportLoginsButton(store: store, scheme: scheme)

                    ExportLoginsButton(store: store, logins: store.logins, scheme: scheme)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ToolbarIconButton(systemName: "plus", accessibilityKey: "Add password") { adding = true }
            }
        }
        .navigationDestination(isPresented: $adding) {
            AddLoginPage(scheme: scheme)
        }
    }
}

/// One login typed in by hand: a website, a username and its password,
/// saved like one Z-Browser offered to save.
private struct AddLoginPage: View {
    let scheme: ColorScheme

    private var store: LoginStore { .shared }
    @Environment(\.dismiss) private var dismiss
    @State private var website = ""
    @State private var username = ""
    @State private var password = ""
    @State private var note = ""
    @State private var problem: String?

    private var canSave: Bool {
        !website.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
    }

    var body: some View {
        SettingsSubpage(title: "Add password", scheme: scheme) {
            VStack(spacing: 0) {
                TextField("Website, like example.com", text: $website)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .modifier(AddLoginField(scheme: scheme))
                SettingsHairline(scheme: scheme)
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .modifier(AddLoginField(scheme: scheme))
                SettingsHairline(scheme: scheme)
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .modifier(AddLoginField(scheme: scheme))
                SettingsHairline(scheme: scheme)
                TextField("Note", text: $note, axis: .vertical)
                    .lineLimit(1...6)
                    .modifier(AddLoginField(scheme: scheme))
                    .padding(.vertical, 6)
            }
            .liftCard(scheme)

            if let problem {
                Text(verbatim: problem)
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                save()
            } label: {
                SettingsRow(title: "Save", systemImage: "checkmark", scheme: scheme) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            .liftCard(scheme)
            .disabled(!canSave)
            .opacity(canSave ? 1 : 0.5)
        }
    }

    private func save() {
        guard let host = LoginStore.host(typed: website) else {
            problem = String(localized: "Enter a website, like example.com.")
            return
        }
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        // Never over a saved one: changing a password is done by signing in.
        guard !store.contains(host: host, username: name) else {
            problem = String(localized: "A password for this account is already saved.")
            return
        }
        if store.save(host: host, username: name, password: password) {
            if !note.isEmpty { store.setNote(note, for: SavedLogin(host: host, username: name, createdAt: nil)) }
            dismiss()
        } else {
            problem = String(localized: "The password couldn\u{2019}t be saved. Try again.")
        }
    }
}

/// Changes a saved login's password and note.
private struct EditLoginPage: View {
    let login: SavedLogin
    let scheme: ColorScheme
    let onSave: (_ password: String, _ note: String) -> Void
    let store: LoginStore
    @Environment(\.dismiss) private var dismiss
    @State private var password: String
    @State private var note: String
    @State private var revealed = false
    @State private var problem: String?

    init(login: SavedLogin, store: LoginStore, password: String, note: String, scheme: ColorScheme, onSave: @escaping (String, String) -> Void) {
        self.login = login
        self.store = store
        self.scheme = scheme
        self.onSave = onSave
        // Starts from the values the detail page read; edited here only.
        _password = State(initialValue: password)
        _note = State(initialValue: note)
    }

    var body: some View {
        SettingsSubpage(title: "Edit password", scheme: scheme) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Group {
                        if revealed {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    .textContentType(.password)
                    .modifier(AddLoginField(scheme: scheme))
                    Button { revealed.toggle() } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(PressedButtonStyle())
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                    .padding(.trailing, 6)
                    .accessibilityLabel(revealed ? "Hide password" : "Show password")
                }
                SettingsHairline(scheme: scheme)
                TextField("Note", text: $note, axis: .vertical)
                    .lineLimit(1...8)
                    .modifier(AddLoginField(scheme: scheme))
                    .padding(.vertical, 6)
            }
            .liftCard(scheme)

            Text("Leave the password empty to have it saved at your next sign-in.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)

            if let problem {
                Text(verbatim: problem)
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                save()
            } label: {
                SettingsRow(title: "Save", systemImage: "checkmark", scheme: scheme) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            .liftCard(scheme)
        }
    }

    private func save() {
        guard store.save(host: login.host, username: login.username, password: password),
              store.setNote(note, for: login) else {
            problem = String(localized: "The password couldn\u{2019}t be saved. Try again.")
            return
        }
        onSave(password, note.trimmingCharacters(in: .whitespacesAndNewlines))
        dismiss()
    }
}

private struct AddLoginField: ViewModifier {
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        content
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .zenFont(16, design: .rounded)
            .foregroundStyle(Palette.ink(scheme))
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
    }
}

private struct LoginDetailPage: View {
    let login: SavedLogin
    let scheme: ColorScheme
    var store: LoginStore = .shared

    @Environment(\.dismiss) private var dismiss
    @State private var password: String?
    @State private var note: String?
    @State private var revealed = false
    @State private var confirmingDelete = false
    @State private var copied: String?
    @State private var editing = false

    var body: some View {
        SettingsSubpage(title: "Password", scheme: scheme) {
            VStack(spacing: 0) {
                field("Website", value: login.host)
                SettingsHairline(scheme: scheme)
                field("Username", value: login.displayName, copy: login.username.isEmpty ? nil : login.username)
                SettingsHairline(scheme: scheme)
                if password?.isEmpty == true {
                    field("Password", value: String(localized: "Saved at your next sign-in"))
                } else {
                    field(
                        "Password",
                        value: revealed ? (password ?? "") : String(repeating: "\u{2022}", count: 10),
                        copy: password,
                        reveal: true
                    )
                }
                if let note, !note.isEmpty {
                    SettingsHairline(scheme: scheme)
                    field("Note", value: note, lines: nil)
                }
            }
            .liftCard(scheme)

            if let copied {
                Text(verbatim: copied)
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                confirmingDelete = true
            } label: {
                SettingsRow(title: "Delete password", systemImage: "trash", scheme: scheme, color: .red) { EmptyView() }
            }
            .buttonStyle(PressedButtonStyle())
            .liftCard(scheme)
        }
        // The list page already asked; the password is read only here.
        .task {
            password = await store.password(for: login)
            note = await store.note(for: login)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { editing = true }
                    .disabled(password == nil)
            }
        }
        .navigationDestination(isPresented: $editing) {
            EditLoginPage(login: login, store: store, password: password ?? "", note: note ?? "", scheme: scheme) { newPassword, newNote in
                password = newPassword
                note = newNote
            }
        }
        .confirmationDialog("Delete this password?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete password", role: .destructive) {
                store.delete(login)
                dismiss()
            }
            Button("common.cancel", role: .cancel) {}
        }
    }

    private func field(_ title: LocalizedStringKey, value: String, copy: String? = nil, reveal: Bool = false, lines: Int? = 2) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                Text(verbatim: value)
                    .zenFont(16, weight: .medium, design: reveal ? .monospaced : .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                    .textSelection(.enabled)
                    .lineLimit(lines)
            }
            Spacer(minLength: 8)
            if reveal {
                Button { revealed.toggle() } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(PressedButtonStyle())
                .accessibilityLabel(revealed ? "Hide password" : "Show password")
            }
            if let copy {
                Button {
                    // Kept on this device only, and gone after a minute.
                    UIPasteboard.general.setItems(
                        [[UIPasteboard.typeAutomatic: copy]],
                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
                    )
                    self.copied = String(localized: "Copied. The clipboard forgets it in a minute.")
                } label: {
                    Image(systemName: "doc.on.doc")
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(PressedButtonStyle())
                .accessibilityLabel("Copy")
            }
        }
        .foregroundStyle(Palette.ink(scheme).opacity(0.7))
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 62)
    }
}

// MARK: - Usernames (Hybrid)

private struct UsernameListPage: View {
    let scheme: ColorScheme

    private var store: UsernameStore { .shared }
    private var settings: CredentialSettings { .shared }
    @State private var deleting: SavedUsername?
    @State private var copied: LoginStore.CopyResult?

    var body: some View {
        SettingsSubpage(title: "Saved usernames", scheme: scheme) {
            UnlockGate(scheme: scheme, reason: String(localized: "Show your saved usernames"), required: settings.usernameAuth) {
                if store.usernames.isEmpty {
                    Text("No usernames yet. In Hybrid mode, Iris offers to save one when you sign in.")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.usernames) { entry in
                            if entry.id != store.usernames.first?.id { SettingsHairline(scheme: scheme) }
                            row(entry)
                        }
                    }
                    .liftCard(scheme)

                    Button {
                        copied = LoginStore.shared.addUsernames(store.usernames)
                    } label: {
                        SettingsRow(
                            title: "Copy to saved passwords",
                            systemImage: "arrow.right.doc.on.clipboard",
                            scheme: scheme,
                            subtitle: "For Full mode: each asks for its password at the next sign-in"
                        ) { EmptyView() }
                    }
                    .buttonStyle(PressedButtonStyle())
                    .liftCard(scheme)

                    if let copied {
                        Text(verbatim: Self.message(copied))
                            .zenFont(13, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete this username?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { entry in
            Button("Delete username", role: .destructive) { store.delete(entry) }
            Button("common.cancel", role: .cancel) {}
        }
    }

    /// What a copy did; a failure is said, never taken for "already there".
    private static func message(_ result: LoginStore.CopyResult) -> String {
        if result.failed > 0 {
            return String(localized: "Couldn\u{2019}t copy to saved passwords. Try again.")
        }
        if result.added > 0 {
            return String(localized: "Copied \(result.added) to saved passwords.")
        }
        return String(localized: "Saved passwords already have all of them.")
    }

    private func row(_ entry: SavedUsername) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: entry.username)
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: entry.host)
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if LoginStore.shared.contains(host: entry.host, username: entry.username) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(Text("In saved passwords"))
            } else {
                // Just this one, for Full mode.
                Button {
                    copied = LoginStore.shared.addUsernames([entry])
                } label: {
                    Image(systemName: "arrow.right.doc.on.clipboard")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(PressedButtonStyle())
                .accessibilityLabel(Text("Copy to saved passwords"))
            }
            Button {
                deleting = entry
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(PressedButtonStyle())
            .accessibilityLabel("Delete username")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 58)
    }
}

// MARK: - To move

/// Logins kept with "Keep for export", waiting to go to another password
/// app. They're never filled from here.
private struct ToMovePage: View {
    let scheme: ColorScheme

    private var store: LoginStore { .toMove }
    @State private var confirmingClear = false

    var body: some View {
        SettingsSubpage(title: "To move", scheme: scheme) {
            UnlockGate(scheme: scheme, reason: String(localized: "Show the logins to move")) {
                if store.logins.isEmpty {
                    Text("Nothing to move. When Iris offers to save a username, \u{201C}Keep for export\u{201D} keeps the whole login here until you move it to Apple Passwords.")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.logins) { login in
                            if login.id != store.logins.first?.id { SettingsHairline(scheme: scheme) }
                            NavigationLink {
                                LoginDetailPage(login: login, scheme: scheme, store: store)
                            } label: {
                                SettingsRow(
                                    title: LocalizedStringKey(stringLiteral: login.host),
                                    systemImage: "globe",
                                    scheme: scheme,
                                    subtitle: LocalizedStringKey(stringLiteral: login.displayName)
                                ) {
                                    SettingsChevron(scheme: scheme)
                                }
                            }
                            .buttonStyle(PressedButtonStyle())
                        }
                    }
                    .liftCard(scheme)

                    ExportLoginsButton(store: store, logins: store.logins, scheme: scheme, removeAfter: true)

                    Button {
                        confirmingClear = true
                    } label: {
                        SettingsRow(title: "Clear the list", systemImage: "trash", scheme: scheme, color: .red) { EmptyView() }
                    }
                    .buttonStyle(PressedButtonStyle())
                    .liftCard(scheme)
                }
            }
        }
        .confirmationDialog("Clear the list?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear the list", role: .destructive) { store.deleteAll() }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("Do it once the logins are in Apple Passwords: Iris keeps no other copy of their passwords.")
        }
    }
}

/// Moves logins to another password app with Credential Exchange. Before
/// iOS 26 it says what's missing instead.
/// Brings in passwords exported by another browser or password app as a
/// CSV file. Logins already here keep their password.
private struct ImportLoginsButton: View {
    let store: LoginStore
    let scheme: ColorScheme

    @State private var choosing = false
    @State private var reading = false
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                result = nil
                choosing = true
            } label: {
                SettingsRow(
                    title: "Import from a CSV file",
                    systemImage: "square.and.arrow.down",
                    scheme: scheme,
                    subtitle: "From Chrome, Safari, Firefox, Bitwarden, 1Password and others"
                ) {
                    if reading { ProgressView() }
                }
                .settingsAnchor("import_csv")
            }
            .buttonStyle(PressedButtonStyle())
            .disabled(reading)
            .liftCard(scheme)
            if let result {
                Text(verbatim: result)
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.commaSeparatedText, .plainText]) { picked in
            guard case .success(let url) = picked else { return }
            Task { await importFile(url) }
        }
    }

    private func importFile(_ url: URL) async {
        reading = true
        defer { reading = false }
        // Read off the main thread: the file may first come from iCloud.
        let found = await Task.detached(priority: .userInitiated) { () -> LoginStore.CSVLogins? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 10_000_000,
                  let data = try? Data(contentsOf: url) else { return nil }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return LoginStore.logins(csv: text)
        }.value
        guard let found else {
            result = String(localized: "Couldn\u{2019}t read that file. Export your passwords as a CSV file and try again.")
            return
        }
        guard !found.logins.isEmpty else {
            result = String(localized: "No passwords found in that file.")
            return
        }
        result = Self.message(store.importLogins(found))
    }

    static func message(_ result: LoginStore.ImportResult) -> String {
        var parts: [String] = []
        if result.added > 0 { parts.append(String(localized: "Added: \(result.added)")) }
        if result.alreadyHere > 0 { parts.append(String(localized: "Already saved: \(result.alreadyHere)")) }
        if result.skipped > 0 { parts.append(String(localized: "Skipped: \(result.skipped)")) }
        if result.failed > 0 { parts.append(String(localized: "Not saved: \(result.failed)")) }
        var message = parts.joined(separator: " \u{00B7} ")
        if result.added > 0 {
            message += "\n" + String(localized: "Now delete the CSV file: it holds your passwords unprotected.")
        }
        return message
    }
}

private struct ExportLoginsButton: View {
    let store: LoginStore
    let logins: [SavedLogin]
    let scheme: ColorScheme
    /// Takes the moved logins off the list once the other app has them.
    var removeAfter = false

    @State private var exporting = false
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if #available(iOS 26.0, *) {
                Button {
                    Task { await export() }
                } label: {
                    SettingsRow(
                        title: "Move to another app",
                        systemImage: "square.and.arrow.up",
                        scheme: scheme,
                        subtitle: "Apple Passwords or another password app"
                    ) {
                        if exporting { ProgressView() }
                    }
                    .settingsAnchor("export_logins")
                }
                .buttonStyle(PressedButtonStyle())
                .disabled(exporting)
                .liftCard(scheme)
            } else {
                Text("Moving logins to another app needs iOS 26. Until then, open one and copy its username and password.")
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.55))
            }
            if let result {
                Text(verbatim: result)
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @available(iOS 26.0, *)
    private func export() async {
        exporting = true
        defer { exporting = false }
        let moving = logins
        do {
            let count = try await CredentialExport.export(moving, from: store)
            if removeAfter {
                for login in moving { store.delete(login) }
            }
            result = String(localized: "Moved \(count) logins.")
        } catch {
            // Closing the system sheet is no news.
            let cancelled = error is CancellationError
                || (error as? ASAuthorizationError)?.code == .canceled
                || (error as NSError).code == NSUserCancelledError
            result = cancelled ? nil : error.localizedDescription
        }
    }
}

// MARK: - Contact info

private struct ContactInfoPage: View {
    let scheme: ColorScheme

    @Bindable private var settings = CredentialSettings.shared
    @State private var draft = ContactInfoStore.shared.info
    @State private var confirmingErase = false

    var body: some View {
        SettingsSubpage(title: "Contact info", scheme: scheme) {
            UnlockGate(
                scheme: scheme,
                reason: String(localized: "Show your contact info"),
                required: settings.contactLocked
            ) {
                form
            }
        }
        .onChange(of: draft) { _, info in ContactInfoStore.shared.save(info) }
        .confirmationDialog("Erase your contact info?", isPresented: $confirmingErase, titleVisibility: .visible) {
            Button("Erase", role: .destructive) {
                ContactInfoStore.shared.erase()
                draft = ContactInfoStore.shared.info
            }
            Button("common.cancel", role: .cancel) {}
        }
    }

    private var format: AddressFormat { AddressFormat.for(draft.country) }

    @ViewBuilder
    private var form: some View {
        SettingsSection(title: "Name", scheme: scheme) {
            VStack(spacing: 0) {
                textRow("First name", $draft.givenName, type: .givenName)
                SettingsHairline(scheme: scheme)
                textRow("Last name", $draft.familyName, type: .familyName)
                SettingsHairline(scheme: scheme)
                textRow("Company (optional)", $draft.organization, type: .organizationName)
            }
            .liftCard(scheme)
        }

        SettingsSection(title: "Contact", scheme: scheme) {
            VStack(spacing: 0) {
                textRow("Email", $draft.email, type: .emailAddress, keyboard: .emailAddress)
                SettingsHairline(scheme: scheme)
                textRow("Phone", $draft.phone, type: .telephoneNumber, keyboard: .phonePad)
            }
            .liftCard(scheme)
        }

        SettingsSection(title: "Address", scheme: scheme) {
            VStack(spacing: 0) {
                NavigationLink {
                    CountryPickerPage(selection: $draft.country, scheme: scheme)
                } label: {
                    SettingsRow(title: "Country or region", systemImage: "globe", scheme: scheme) {
                        HStack(spacing: 8) {
                            Text(verbatim: Locale.current.localizedString(forRegionCode: draft.country) ?? draft.country)
                                .zenFont(15, design: .rounded)
                                .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                            SettingsChevron(scheme: scheme)
                        }
                    }
                }
                .buttonStyle(PressedButtonStyle())
                ForEach(format.fields) { field in
                    SettingsHairline(scheme: scheme)
                    addressRow(field)
                }
            }
            .liftCard(scheme)
        }

        Text("Fills name, email, phone and address fields when you tap \u{201C}Fill contact info\u{201D} in the keyboard bar. Kept in this iPhone\u{2019}s Keychain, never synced; a password-protected backup carries it.")
            .zenFont(13, design: .rounded)
            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
            .frame(maxWidth: .infinity, alignment: .leading)

        Button {
            confirmingErase = true
        } label: {
            SettingsRow(title: "Erase contact info", systemImage: "trash", scheme: scheme, color: .red) { EmptyView() }
        }
        .buttonStyle(PressedButtonStyle())
        .liftCard(scheme)
    }

    private func addressRow(_ field: AddressField) -> some View {
        let label = format.label(for: field)
        switch field {
        case .line1: return textRow(label, $draft.line1, type: .streetAddressLine1)
        case .line2: return textRow(label, $draft.line2, type: .streetAddressLine2)
        case .city: return textRow(label, $draft.city, type: .addressCity)
        case .region: return textRow(label, $draft.region, type: .addressState)
        case .postalCode: return textRow(label, $draft.postalCode, type: .postalCode, keyboard: .numbersAndPunctuation)
        }
    }

    private func textRow(
        _ label: String,
        _ text: Binding<String>,
        type: UITextContentType,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        TextField(LocalizedStringKey(label), text: text)
            .textContentType(type)
            .keyboardType(keyboard)
            .autocorrectionDisabled()
            .zenFont(16, design: .rounded)
            .foregroundStyle(Palette.ink(scheme))
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
    }
}

/// Every country, searchable, by name in the reader's language.
private struct CountryPickerPage: View {
    @Binding var selection: String
    let scheme: ColorScheme

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    private let countries = ContactInfoStore.countries()

    private var shown: [(code: String, name: String)] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return countries }
        return countries.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.code.caseInsensitiveCompare(query) == .orderedSame }
    }

    var body: some View {
        List(shown, id: \.code) { country in
            Button {
                selection = country.code
                dismiss()
            } label: {
                HStack {
                    Text(verbatim: country.name)
                        .foregroundStyle(Palette.ink(scheme))
                    Spacer()
                    if country.code == selection {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Palette.coral(scheme))
                    }
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle("Country or region")
        .navigationBarTitleDisplayMode(.inline)
    }
}
