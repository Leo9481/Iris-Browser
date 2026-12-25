import LocalAuthentication
import SwiftUI

/// Settings › Security: the Z-Browser code (a code of the app's own, asked
/// by every lock instead of the iPhone's passcode, optionally after Face
/// ID), and every lock it answers: private tabs, filling, contact info.
struct ZBrowserCodeSettingsPage: View {
    let scheme: ColorScheme

    private var code: ZBrowserCode { .shared }
    @Bindable private var privateTabs = PrivateTabsSettings.shared
    @Bindable private var credentials = CredentialSettings.shared
    @State private var working = false
    @State private var message: String?
    /// Read once: asking iOS makes a new LAContext each time.
    @State private var biometry = ZBrowserCode.biometry

    var body: some View {
        SettingsSubpage(title: "Security", scheme: scheme) {
            SettingsSection(title: "Iris code", scheme: scheme) {
                codeSection
            }

            SettingsSection(title: "Private tabs", scheme: scheme) {
                SettingsToggleRow(
                    title: "Lock private tabs",
                    systemImage: code.isSet ? "lock.rectangle" : "faceid",
                    scheme: scheme,
                    subtitle: code.isSet
                        ? "Iris code every time you open them"
                        : "Face ID or passcode every time you open them",
                    isOn: Binding(
                        get: { privateTabs.lockEnabled },
                        set: { on in
                            if on {
                                privateTabs.lockEnabled = true
                            } else {
                                // Only the owner takes the lock off.
                                Task {
                                    if await DeviceOwner.confirm(String(localized: "Remove the lock on private tabs")) {
                                        privateTabs.lockEnabled = false
                                    }
                                }
                            }
                        }
                    )
                )
                .settingsAnchor("lock_private_tabs")
                .liftCard(scheme)
            }

            SettingsSection(title: "Autofill", scheme: scheme) {
                autofillSection
            }
        }
    }

    /// The locks on filling. Saved passwords always ask: iOS (or, without
    /// a passcode, the code) locks each one.
    @ViewBuilder
    private var autofillSection: some View {
        VStack(spacing: 0) {
            SettingsToggleRow(
                title: code.isSet ? "Iris code before filling" : "Face ID before filling",
                systemImage: code.isSet ? "lock.rectangle" : "faceid",
                scheme: scheme,
                subtitle: "Usernames in Hybrid mode, and to see them",
                isOn: Binding(
                    get: { credentials.usernameAuth },
                    set: { on in
                        if on {
                            credentials.usernameAuth = true
                        } else {
                            // Only the owner takes the lock off.
                            Task {
                                if await DeviceOwner.confirm(String(localized: "Remove the lock before filling")) {
                                    credentials.usernameAuth = false
                                }
                            }
                        }
                    }
                )
            )
            SettingsHairline(scheme: scheme)
            SettingsToggleRow(
                title: "Lock contact info",
                systemImage: code.isSet ? "lock.rectangle" : "faceid",
                scheme: scheme,
                subtitle: "Asked to open it and before every fill",
                isOn: Binding(
                    get: { credentials.contactLocked },
                    set: { on in
                        if on {
                            credentials.contactLocked = true
                        } else {
                            Task {
                                if await DeviceOwner.confirm(String(localized: "Remove the lock on your contact info")) {
                                    credentials.contactLocked = false
                                }
                            }
                        }
                    }
                )
            )
            .settingsAnchor("lock_contact_info")
        }
        .liftCard(scheme)

        Text("Saved passwords always ask for Face ID, the passcode or the Iris code before filling.")
            .zenFont(13, design: .rounded)
            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var codeSection: some View {
        VStack(spacing: 0) {
            SettingsToggleRow(
                title: "Use an Iris code",
                systemImage: "lock.rectangle",
                scheme: scheme,
                subtitle: "Asked instead of the iPhone\u{2019}s passcode",
                isOn: Binding(
                    get: { code.isSet },
                    set: { on in
                        Task {
                            if on { await turnOn() } else { await turnOff() }
                        }
                    }
                )
            )
            .settingsAnchor("iris_code")
            .disabled(working)

            if code.isSet {
                if biometry != .none {
                    SettingsHairline(scheme: scheme)
                    SettingsToggleRow(
                        title: biometry == .touchID ? "Use Touch ID with the code" : "Use Face ID with the code",
                        systemImage: biometry == .touchID ? "touchid" : "faceid",
                        scheme: scheme,
                        subtitle: biometry == .touchID
                            ? "Touch ID first, the code if it fails"
                            : "Face ID first, the code if it fails",
                        isOn: Binding(
                            get: { code.usesFaceID },
                            set: { on in Task { await setFaceID(on) } }
                        )
                    )
                    .disabled(working)
                }

                SettingsHairline(scheme: scheme)
                Button {
                    Task { await change() }
                } label: {
                    SettingsRow(title: "Change code", systemImage: "key", scheme: scheme) {
                        if working { ProgressView() }
                    }
                    .settingsAnchor("change_code")
                }
                .buttonStyle(PressedButtonStyle())
                .disabled(working)
            }
        }
        .liftCard(scheme)

        if let message {
            Text(verbatim: message)
                .zenFont(14, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        Text("The code locks private tabs, passkeys, saved passwords, contact info and the passwords in backups. Someone who knows your iPhone\u{2019}s passcode still can\u{2019}t open them. After 5 wrong codes, each try has to wait longer. If you forget the code, the only way back is to erase what it locks.")
            .zenFont(13, design: .rounded)
            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
            .frame(maxWidth: .infinity, alignment: .leading)

        Text("Passkeys stored in the Secure Enclave also ask for Face ID or the iPhone\u{2019}s passcode after the code: the chip only accepts those.")
            .zenFont(13, design: .rounded)
            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Actions

    /// Asks the owner as things are now (Face ID or the iPhone's passcode),
    /// then for a new code twice.
    private func turnOn() async {
        guard !working else { return }
        working = true
        defer { working = false }
        message = nil
        if DeviceOwner.hasPasscode {
            guard await DeviceOwner.confirm(String(localized: "Set an Iris code")) else { return }
        }
        guard let new = await ZBrowserCodePrompt.create() else { return }
        message = await code.set(new)
            ? String(localized: "The Iris code is on.")
            : String(localized: "The code couldn\u{2019}t be saved. Try again.")
    }

    /// Only with the code itself: Face ID alone can't turn it off.
    private func turnOff() async {
        guard !working else { return }
        working = true
        defer { working = false }
        message = nil
        guard await ZBrowserCodePrompt.ask(reason: String(localized: "Turn off the Iris code"), faceID: false) else { return }
        code.remove()
        if DeviceOwner.hasPasscode {
            message = String(localized: "The Iris code is off. The locks ask for Face ID or the iPhone\u{2019}s passcode again.")
        } else {
            message = String(localized: "The Iris code is off. Without a passcode on this iPhone, saved passwords can\u{2019}t be used until you set a code again.")
        }
    }

    /// Turning Face ID on asks for the code; turning it off only makes the
    /// locks stricter, so it needs nothing.
    private func setFaceID(_ on: Bool) async {
        guard !working, on != code.usesFaceID else { return }
        if on {
            working = true
            defer { working = false }
            guard await ZBrowserCodePrompt.ask(reason: String(localized: "Use Face ID with the code"), faceID: false) else { return }
        }
        code.usesFaceID = on
    }

    private func change() async {
        guard !working else { return }
        working = true
        defer { working = false }
        message = nil
        guard await ZBrowserCodePrompt.ask(reason: String(localized: "Enter your current Iris code"), faceID: false),
              let new = await ZBrowserCodePrompt.create() else { return }
        message = await code.set(new)
            ? String(localized: "The code was changed.")
            : String(localized: "The code couldn\u{2019}t be saved. Try again.")
    }
}
