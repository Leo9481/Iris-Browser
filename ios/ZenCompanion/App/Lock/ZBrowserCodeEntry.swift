import LocalAuthentication
import SwiftUI
import UIKit

/// Shows the code screen over whatever is in front (a sheet included) and
/// waits for its answer. One screen at a time: a second request waits for
/// the first to finish.
@MainActor
enum ZBrowserCodePrompt {
    private static var queue: Task<ZBrowserCodeEntry.Outcome, Never>?

    /// Asks for the code with [reason]. True once it's right.
    /// Without [faceID], only the code itself: for turning the code off,
    /// changing it or adding Face ID, which Face ID alone mustn't do.
    static func ask(reason: String, faceID: Bool = true) async -> Bool {
        await enqueue(.check(reason: reason, faceID: faceID)) == .confirmed
    }

    /// Asks for a new code, twice. The code, or nil when cancelled.
    static func create() async -> String? {
        if case .created(let code) = await enqueue(.create) { return code }
        return nil
    }

    private static func enqueue(_ mode: ZBrowserCodeEntry.Mode) async -> ZBrowserCodeEntry.Outcome {
        let previous = queue
        let task = Task { @MainActor in
            _ = await previous?.value
            return await present(mode)
        }
        queue = task
        return await task.value
    }

    private final class Once {
        var done = false
    }

    private static func present(_ mode: ZBrowserCodeEntry.Mode) async -> ZBrowserCodeEntry.Outcome {
        // Face ID's sheet may still be going away: wait a moment for the app
        // to be itself again rather than give up.
        var waited = 0
        while UIApplication.shared.applicationState != .active, waited < 20 {
            try? await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
        guard let presenter = BrowserDownloads.topViewController() else { return .cancelled }
        return await withCheckedContinuation { continuation in
            let once = Once()
            weak var shown: UIViewController?
            let host = UIHostingController(rootView: ZBrowserCodeEntry(mode: mode) { outcome in
                guard !once.done else { return }
                once.done = true
                // Answered once the screen is gone, so whatever comes next
                // (another lock, a share sheet) can be shown.
                if let shown {
                    shown.dismiss(animated: true) { continuation.resume(returning: outcome) }
                } else {
                    continuation.resume(returning: outcome)
                }
            })
            // A card on iPad and on a wide screen, the whole screen on a
            // phone; never swiped away, so the answer always comes back.
            host.modalPresentationStyle = .formSheet
            host.isModalInPresentation = true
            shown = host
            presenter.present(host, animated: true)
        }
    }
}

/// The code screen: six dots, a number pad, and for checking, Face ID
/// again and a way out for a forgotten code.
struct ZBrowserCodeEntry: View {
    enum Mode: Equatable {
        case check(reason: String, faceID: Bool)
        case create
    }

    enum Outcome: Equatable {
        case confirmed
        case created(String)
        case cancelled
    }

    let mode: Mode
    let finish: (Outcome) -> Void

    @Environment(\.colorScheme) private var scheme
    private var code: ZBrowserCode { .shared }

    @State private var digits = ""
    /// For a new code: the first entry, waiting to be repeated.
    @State private var firstEntry: String?
    @State private var message: String?
    @State private var checking = false
    @State private var wrongCount = 0
    @State private var confirmingReset = false
    /// Counts up when a wait ends, so the pad turns back on.
    @State private var waitsEnded = 0
    /// Read once: asking iOS makes a new LAContext each time.
    @State private var biometry = ZBrowserCode.biometry
    @FocusState private var keyboardFocus: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Palette.coral(scheme))
                        .padding(.top, 12)
                        .accessibilityHidden(true)

                    Text(verbatim: title)
                        .zenFont(18, weight: .semibold, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme))
                        .multilineTextAlignment(.center)

                    dots

                    status
                        .frame(minHeight: 40, alignment: .top)

                    ZBrowserCodePad(
                        scheme: scheme,
                        typingEnabled: canType,
                        showsFaceID: showsFaceID,
                        biometry: biometry,
                        type: press,
                        delete: { if !digits.isEmpty { digits.removeLast() } },
                        faceID: retryFaceID
                    )

                    if case .check = mode {
                        Button("Forgot code?") { confirmingReset = true }
                            .zenFont(15, weight: .medium, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                            .confirmationDialog(
                                "Erase what the code locks?",
                                isPresented: $confirmingReset,
                                titleVisibility: .visible
                            ) {
                                Button("Erase and turn off the code", role: .destructive) {
                                    code.eraseLockedDataAndRemove()
                                    finish(.cancelled)
                                }
                            } message: {
                                Text("Without the code, the only way in is to start over: your saved passwords, passkeys, contact info and private tabs are erased, and the code is turned off. This can't be undone.")
                            }
                    }
                }
                .frame(maxWidth: 340)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
                // A hardware keyboard types the code too (iPad).
                .focusable()
                .focusEffectDisabled()
                .focused($keyboardFocus)
                .onKeyPress(phases: .down) { key in
                    if key.key == .delete {
                        guard canType, !digits.isEmpty else { return .ignored }
                        digits.removeLast()
                        return .handled
                    }
                    guard canType, key.characters.count == 1, let digit = key.characters.first,
                          digit.isASCII, digit.isNumber else { return .ignored }
                    press(digit)
                    return .handled
                }
                .onAppear { keyboardFocus = true }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Palette.background(scheme).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { finish(.cancelled) }
                }
            }
        }
        .sensoryFeedback(.error, trigger: wrongCount)
        .task(id: code.attempts.waitUntil) {
            guard let until = code.attempts.waitUntil else { return }
            let left = until.timeIntervalSinceNow
            if left > 0 {
                try? await Task.sleep(for: .seconds(left))
                guard !Task.isCancelled else { return }
            }
            waitsEnded += 1
        }
    }

    // MARK: Parts

    private var title: String {
        switch mode {
        case .check(let reason, _): reason
        case .create:
            firstEntry == nil
                ? String(localized: "Choose a 6-digit Iris code")
                : String(localized: "Enter the new code again")
        }
    }

    private var showsFaceID: Bool {
        guard case .check(_, let faceID) = mode, faceID else { return false }
        return code.usesFaceID && biometry != .none
    }

    /// Digits can be typed: not while checking or waiting after wrong codes.
    private var canType: Bool { !checking && waitUntil == nil }

    private var waitUntil: Date? {
        guard case .check = mode else { return nil }
        // Read so the screen is drawn again once the wait is over.
        _ = waitsEnded
        return code.waitUntil()
    }

    private var dots: some View {
        HStack(spacing: 16) {
            ForEach(0..<ZBrowserCode.length, id: \.self) { index in
                Circle()
                    .strokeBorder(Palette.ink(scheme).opacity(0.5), lineWidth: 1.5)
                    .background(Circle().fill(index < digits.count ? Palette.ink(scheme) : .clear))
                    .frame(width: 14, height: 14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(digits.count) of \(ZBrowserCode.length) digits entered"))
    }

    @ViewBuilder
    private var status: some View {
        if let until = waitUntil {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, until.timeIntervalSince(context.date))
                Text("Too many wrong codes. Try again in \(Duration.seconds(left.rounded(.up)).formatted(.time(pattern: .minuteSecond))).")
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
        } else if checking {
            ProgressView()
        } else if let message {
            Text(verbatim: message)
                .zenFont(14, design: .rounded)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Typing

    private func press(_ digit: Character) {
        guard digits.count < ZBrowserCode.length, !checking else { return }
        message = nil
        digits.append(digit)
        if digits.count == ZBrowserCode.length { complete(digits) }
    }

    private func complete(_ entered: String) {
        switch mode {
        case .check:
            checking = true
            Task {
                let result = await code.check(entered)
                checking = false
                digits = ""
                switch result {
                case .right:
                    finish(.confirmed)
                case .wrong(let left):
                    wrongCount += 1
                    message = left > 0
                        ? String(localized: "Wrong code. \(left) tries left before a wait.")
                        : String(localized: "Wrong code.")
                case .wait:
                    wrongCount += 1
                    message = nil
                }
            }
        case .create:
            if let first = firstEntry {
                if first == entered {
                    finish(.created(entered))
                } else {
                    wrongCount += 1
                    firstEntry = nil
                    digits = ""
                    message = String(localized: "The codes didn\u{2019}t match. Choose one again.")
                }
            } else {
                firstEntry = entered
                digits = ""
            }
        }
    }

    private func retryFaceID() {
        guard case .check(let reason, true) = mode else { return }
        Task {
            let context = LAContext()
            context.localizedFallbackTitle = String(localized: "Use Iris code")
            if (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)) == true {
                finish(.confirmed)
            }
        }
    }
}

/// The number pad: 1 to 9, then Face ID (or a gap), 0 and delete.
private struct ZBrowserCodePad: View {
    let scheme: ColorScheme
    /// Digits and delete; Face ID stays usable during a wait.
    let typingEnabled: Bool
    let showsFaceID: Bool
    let biometry: LABiometryType
    let type: (Character) -> Void
    let delete: () -> Void
    let faceID: () -> Void

    private let rows: [[Character]] = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]

    var body: some View {
        Grid(horizontalSpacing: 22, verticalSpacing: 14) {
            ForEach(rows, id: \.self) { row in
                GridRow {
                    ForEach(row, id: \.self) { digit in
                        key(digit)
                    }
                }
            }
            GridRow {
                if showsFaceID {
                    Button(action: faceID) {
                        Image(systemName: biometry == .touchID ? "touchid" : "faceid")
                            .font(.system(size: 26, weight: .regular))
                            .frame(width: 72, height: 72)
                    }
                    .foregroundStyle(Palette.ink(scheme))
                    .accessibilityLabel(Text(biometry == .touchID ? "Use Touch ID" : "Use Face ID"))
                } else {
                    Color.clear.frame(width: 72, height: 72)
                }
                key("0")
                Button(action: delete) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 22, weight: .regular))
                        .frame(width: 72, height: 72)
                }
                .foregroundStyle(Palette.ink(scheme))
                .accessibilityLabel(Text("Delete"))
                .disabled(!typingEnabled)
                .opacity(typingEnabled ? 1 : 0.4)
            }
        }
    }

    private func key(_ digit: Character) -> some View {
        Button {
            type(digit)
        } label: {
            Text(verbatim: String(digit))
                .font(.system(size: 30, weight: .regular, design: .rounded))
                .foregroundStyle(Palette.ink(scheme))
                .frame(width: 72, height: 72)
                .background(Circle().fill(Palette.ink(scheme).opacity(0.08)))
        }
        .buttonStyle(.plain)
        .disabled(!typingEnabled)
        .opacity(typingEnabled ? 1 : 0.4)
    }
}
