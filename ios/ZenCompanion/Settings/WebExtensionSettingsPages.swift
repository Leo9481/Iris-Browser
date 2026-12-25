import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Settings › Browser › Extensions: the installed browser extensions with a
/// switch each, and ways to add more (a link, a file or folder from Files).
/// Extensions need iOS 18.4; before that the page says so.
struct WebExtensionSettingsPage: View {
    let scheme: ColorScheme

    var body: some View {
        if #available(iOS 18.4, *) {
            WebExtensionList(scheme: scheme, host: .shared)
        } else {
            SettingsSubpage(title: "Extensions", scheme: scheme) {
                Text("Browser extensions need iOS 18.4 or later.")
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .liftCard(scheme)
            }
        }
    }
}

@available(iOS 18.4, *)
private struct WebExtensionList: View {
    let scheme: ColorScheme
    let host: WebExtensionHost

    private let store = WebExtensionStore.shared
    @State private var link = ""
    @State private var working = false
    @State private var message: String?
    @State private var importing = false
    @State private var review: WebExtensionDraft?

    var body: some View {
        SettingsSubpage(title: "Extensions", scheme: scheme) {
            SettingsSection(title: "Installed", scheme: scheme) {
                if store.extensions.isEmpty {
                    Text("No extensions yet. Add one from a Chrome Web Store or Firefox Add-ons link, or from a file below.")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .liftCard(scheme)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.extensions) { item in
                            if item.id != store.extensions.first?.id {
                                SettingsHairline(scheme: scheme)
                            }
                            WebExtensionRow(item: item, scheme: scheme, host: host)
                        }
                    }
                    .liftCard(scheme)
                }
            }

            // Only extensions that are on: one that is off has nothing to
            // show in the menu. Its pin is kept for when it's back on.
            let pinnable = store.extensions.filter(\.enabled)
            if !pinnable.isEmpty {
                SettingsSection(title: "Pinned in the menu", scheme: scheme) {
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(spacing: 0) {
                            ForEach(pinnable) { item in
                                if item.id != pinnable.first?.id {
                                    SettingsHairline(scheme: scheme)
                                }
                                PinToggleRow(id: item.id, name: item.name, scheme: scheme)
                            }
                        }
                        .liftCard(scheme)
                        Text("Pinned extensions sit in a row at the bottom of the page menu. The rest are one tap away under the puzzle-piece button there.")
                            .zenFont(12, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                            .padding(.horizontal, 4)
                    }
                }
                .settingsAnchor("pinned_extensions")
            }

            SettingsSection(title: "Add", scheme: scheme) {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "link")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                            .frame(width: 20)
                        TextField("Store page or file link", text: $link)
                            .zenFont(16, design: .rounded)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit(addFromLink)
                        Button("Add", action: addFromLink)
                            .zenFont(16, weight: .semibold, design: .rounded)
                            .foregroundStyle(Palette.coral(scheme))
                            .disabled(ExtensionLink.parse(link) == nil || working)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)

                    SettingsHairline(scheme: scheme)

                    Button {
                        importing = true
                    } label: {
                        SettingsRow(title: "Add from Files", systemImage: "doc.badge.plus", scheme: scheme) {
                            if working { ProgressView() }
                        }
                        .settingsAnchor("add_extension")
                    }
                    .buttonStyle(PressedButtonStyle())
                    .disabled(working)

                    SettingsHairline(scheme: scheme)

                    NavigationLink {
                        AppStoreExtensionGuide(scheme: scheme)
                    } label: {
                        SettingsRow(title: "Safari extensions from App Store apps", systemImage: "app.badge", scheme: scheme) {
                            SettingsChevron(scheme: scheme)
                        }
                        .settingsAnchor("app_store_extensions")
                    }
                    .buttonStyle(PressedButtonStyle())
                }
                .liftCard(scheme)
            }

            if let message {
                Text(verbatim: message)
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("Extensions in the Chrome and Firefox format work here: a .zip, .xpi or .crx file, or a folder with a manifest.json. So do Safari extensions inside App Store apps (.ipa files). An extension can read and change everything on the sites it may reach, so only install ones you trust.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip, .folder, .data]) { result in
            guard case .success(let url) = result else { return }
            prepare { try await host.draft(fromFile: url) }
        }
        .sheet(item: $review) { draft in
            WebExtensionReviewView(draft: draft, scheme: scheme, host: host) {
                review = nil
                install(draft)
            } cancel: {
                review = nil
                host.cancel(draft)
            }
            .interactiveDismissDisabled()
        }
    }

    private func addFromLink() {
        let text = link
        guard ExtensionLink.parse(text) != nil, !working else { return }
        prepare {
            let draft = try await host.draft(fromLink: text)
            link = ""
            return draft
        }
    }

    private func prepare(_ read: @escaping () async throws -> WebExtensionDraft) {
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                review = try await read()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func install(_ draft: WebExtensionDraft) {
        do {
            let item = try host.install(draft)
            message = String(localized: "\u{201C}\(item.name)\u{201D} installed. It works on pages opened or reloaded from now on.")
        } catch {
            message = error.localizedDescription
        }
    }
}

/// How to install the Safari extension inside an App Store app: get the
/// app's .ipa with ipatool on a computer, then add it from Files.
private struct AppStoreExtensionGuide: View {
    let scheme: ColorScheme

    private static let commands = """
    ipatool auth login --email name@example.com
    ipatool search "App name" --limit 5
    ipatool download --bundle-identifier com.example.app --purchase --output app.ipa
    """

    var body: some View {
        SettingsSubpage(title: "Safari extensions from App Store apps", scheme: scheme) {
            paragraph("Safari extensions that come inside App Store apps work here too. The extension is taken out of the app\u{2019}s .ipa file; the app itself isn\u{2019}t installed or run.")

            SettingsSection(title: "Get the .ipa", scheme: scheme) {
                VStack(alignment: .leading, spacing: 12) {
                    paragraph("On a computer, download ipatool version 2.7.0 from github.com/majd/ipatool/releases (newer versions can\u{2019}t find the account\u{2019}s country for now) and sign in with an Apple ID: a spare one is better than your main account. Then find the app and download it:")
                    Text(verbatim: Self.commands)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Palette.ink(scheme).opacity(0.85))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Palette.ink(scheme).opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    paragraph("On Windows, type .\\ipatool.exe instead of ipatool. The search lists each app\u{2019}s bundleID: put it after --bundle-identifier.")
                    paragraph("Paid apps must be bought with that account first. If getting a free one fails (a billing problem, or a long error), get it once with that Apple ID in the App Store of a Mac, iPhone or iPad the app is made for, then download again without --purchase.")
                }
                .padding(16)
                .liftCard(scheme)
            }

            SettingsSection(title: "Install it", scheme: scheme) {
                paragraph("Copy the .ipa to this iPhone, in Files for example. Then, in Extensions, tap Add from Files and pick it.")
                    .padding(16)
                    .liftCard(scheme)
            }

            SettingsSection(title: "Good to know", scheme: scheme) {
                paragraph("Extensions that need their own app, to check a subscription, sign in or sync settings, may not fully work, as the app doesn\u{2019}t run here. Use only extensions you got yourself, and don\u{2019}t share the files.")
                    .padding(16)
                    .liftCard(scheme)
            }
        }
    }

    private func paragraph(_ key: LocalizedStringKey) -> some View {
        Text(key)
            .zenFont(14, design: .rounded)
            .foregroundStyle(Palette.ink(scheme).opacity(0.75))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One extension in the list: its name and version, its switch, and a way
/// in to its page.
/// One extension's pin switch, in the list of what the menu's row shows.
private struct PinToggleRow: View {
    let id: UUID
    let name: String
    let scheme: ColorScheme

    var body: some View {
        let pins = PinnedExtensions.shared
        Toggle(isOn: Binding(get: { pins.isPinned(id) }, set: { pins.setPinned($0, for: id) })) {
            HStack(spacing: 12) {
                IrisIconBadge(systemName: "pin", isOn: pins.isPinned(id))
                Text(verbatim: name)
                    .zenFont(16, weight: .medium, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                    .lineLimit(2)
            }
        }
        .tint(Palette.accent(scheme))
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
    }
}

@available(iOS 18.4, *)
private struct WebExtensionRow: View {
    let item: InstalledWebExtension
    let scheme: ColorScheme
    let host: WebExtensionHost

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink {
                WebExtensionDetailPage(id: item.id, scheme: scheme, host: host)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.name)
                            .zenFont(16, weight: .medium, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme))
                            .lineLimit(2)
                        if let error = host.state.loadErrors[item.id] {
                            Text(verbatim: error)
                                .zenFont(12, design: .rounded)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        } else if let version = item.version {
                            Text(verbatim: version)
                                .zenFont(12, design: .rounded)
                                .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                        }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressedButtonStyle())

            Toggle("Turn on this extension", isOn: Binding(
                get: { WebExtensionStore.shared.item(item.id)?.enabled ?? false },
                set: { WebExtensionStore.shared.setEnabled($0, for: item.id) }
            ))
            .labelsHidden()
            .tint(Palette.coral(scheme))
            .accessibilityLabel(Text(verbatim: item.name))
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 62)
    }
}

/// One extension: its switches, what it may do and reach, its options page,
/// and Remove.
@available(iOS 18.4, *)
private struct WebExtensionDetailPage: View {
    let id: UUID
    let scheme: ColorScheme
    let host: WebExtensionHost

    private let store = WebExtensionStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingRemove = false

    var body: some View {
        if let item = store.item(id) {
            content(item)
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }

    private func content(_ item: InstalledWebExtension) -> some View {
        let review = ExtensionPermissionReview(
            permissions: item.grantedPermissions, matchPatterns: item.grantedMatchPatterns
        )
        return SettingsSubpage(title: "Extension", scheme: scheme) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: item.name)
                    .zenFont(20, weight: .semibold, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                let byline = [item.version.map { "v\($0)" }, item.sourceName].compactMap { $0 }.joined(separator: " · ")
                Text(verbatim: byline)
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                if let error = host.state.loadErrors[id] {
                    Text(verbatim: error)
                        .zenFont(14, weight: .medium, design: .rounded)
                        .foregroundStyle(.red)
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "Turn on this extension",
                    systemImage: "power",
                    scheme: scheme,
                    isOn: Binding(
                        get: { store.item(id)?.enabled ?? false },
                        set: { store.setEnabled($0, for: id) }
                    )
                )
                if store.item(id)?.enabled == true {
                    SettingsHairline(scheme: scheme)
                    SettingsToggleRow(
                        title: "Pinned in the menu",
                        systemImage: "pin",
                        scheme: scheme,
                        isOn: Binding(
                            get: { PinnedExtensions.shared.isPinned(id) },
                            set: { PinnedExtensions.shared.setPinned($0, for: id) }
                        )
                    )
                }
                SettingsHairline(scheme: scheme)
                SettingsToggleRow(
                    title: "Run in private tabs",
                    systemImage: "eyeglasses",
                    scheme: scheme,
                    subtitle: "From the next private tab you open",
                    isOn: Binding(
                        get: { store.item(id)?.runsInPrivateTabs ?? false },
                        set: { store.setRunsInPrivateTabs($0, for: id) }
                    )
                )
                SettingsHairline(scheme: scheme)
                let popupSize = store.item(id)?.popupFit ?? .fit
                SettingsRow(title: "Popup size", systemImage: "arrow.up.left.and.arrow.down.right", scheme: scheme) {
                    Menu {
                        ForEach(WebExtensionPopupSize.allCases) { size in
                            Button {
                                store.setPopupSize(size, for: id)
                            } label: {
                                if popupSize == size {
                                    Label(size.title, systemImage: "checkmark")
                                } else {
                                    Text(size.title)
                                }
                            }
                        }
                    } label: {
                        SettingsMenuValue(text: popupSize.title, scheme: scheme)
                    }
                }
            }
            .liftCard(scheme)
            Text("For a popup made for a wider screen. Fit to screen shrinks it a little when needed, As designed shows its whole layout smaller, and Full size keeps the text big and lets the layout reflow.")
                .zenFont(12, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)

            SettingsSection(title: "Permissions", scheme: scheme) {
                WebExtensionLines(
                    lines: review.permissions.map(\.title),
                    empty: String(localized: "None"),
                    scheme: scheme
                )
            }
            SettingsSection(title: "Sites", scheme: scheme) {
                WebExtensionLines(
                    lines: review.allSites ? [String(localized: "Every website")] : review.sites,
                    empty: String(localized: "Only the tab you\u{2019}re on, when you use it"),
                    scheme: scheme
                )
            }

            if host.state.loaded.contains(id) {
                WebExtensionErrorsSection(id: id, scheme: scheme, host: host)
            }

            VStack(spacing: 0) {
                if host.state.loaded.contains(id), host.hasOptionsPage(id) {
                    NavigationLink {
                        WebExtensionOptionsPage(id: id, name: item.name, host: host)
                    } label: {
                        SettingsRow(title: "Options", systemImage: "slider.horizontal.3", scheme: scheme) {
                            SettingsChevron(scheme: scheme)
                        }
                    }
                    .buttonStyle(PressedButtonStyle())
                    SettingsHairline(scheme: scheme)
                }
                Button {
                    confirmingRemove = true
                } label: {
                    SettingsRow(title: "Remove", systemImage: "trash", scheme: scheme, color: .red) { EmptyView() }
                }
                .buttonStyle(PressedButtonStyle())
                .confirmationDialog(
                    Text("Remove \u{201C}\(item.name)\u{201D}?"),
                    isPresented: $confirmingRemove,
                    titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive) { store.remove(id) }
                } message: {
                    Text("The extension and its files are removed from Iris.")
                }
            }
            .liftCard(scheme)

            if let source = item.sourceURL {
                Text(verbatim: source.absoluteString)
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// An extension's options page, as the extension draws it.
@available(iOS 18.4, *)
private struct WebExtensionOptionsPage: View {
    let id: UUID
    let name: String
    let host: WebExtensionHost

    var body: some View {
        WebExtensionWebView(make: { host.optionsWebView(for: id) })
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(Text(verbatim: name))
            .navigationBarTitleDisplayMode(.inline)
    }
}

@available(iOS 18.4, *)
private struct WebExtensionWebView: UIViewRepresentable {
    let make: () -> WKWebView?

    func makeUIView(context: Context) -> UIView {
        make() ?? UIView()
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// A list of permissions or sites, one per line.
private struct WebExtensionLines: View {
    let lines: [String]
    let empty: String
    let scheme: ColorScheme

    var body: some View {
        Text(verbatim: lines.isEmpty ? empty : lines.joined(separator: "\n"))
            .zenFont(14, design: .rounded)
            .foregroundStyle(Palette.ink(scheme).opacity(0.8))
            .lineSpacing(6)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .liftCard(scheme)
    }
}

extension WebExtensionPopupSize {
    var title: String {
        switch self {
        case .fit: String(localized: "Fit to screen")
        case .designed: String(localized: "As designed")
        case .full: String(localized: "Full size")
        }
    }
}

/// What went wrong in an extension, newest first, to read or copy.
/// Closed at first, so Remove below it stays in reach; the log is read
/// once it's opened.
@available(iOS 18.4, *)
private struct WebExtensionErrorsSection: View {
    let id: UUID
    let scheme: ColorScheme
    let host: WebExtensionHost

    @State private var log: ExtensionErrorLog?
    @State private var isOpen = false

    var body: some View {
        SettingsSection(title: "Errors", scheme: scheme) {
            Button {
                withAnimation(.snappy) { isOpen.toggle() }
            } label: {
                HStack {
                    Text(isOpen ? "Hide errors" : "Show errors")
                        .zenFont(16, weight: .medium, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink(scheme).opacity(0.3))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 54)
                .contentShape(Rectangle())
                .liftCard(scheme)
            }
            .buttonStyle(.plain)
            if isOpen {
                details
            }
        }
        .task(id: "\(id.uuidString)-\(host.state.actionRevision)-\(isOpen)") {
            guard isOpen else { return }
            log = await host.errorLog(for: id)
        }
    }

    @ViewBuilder
    private var details: some View {
        let status = host.statusLines(for: id)
        if !status.isEmpty {
            WebExtensionLines(lines: status, empty: "", scheme: scheme)
        }
        switch log {
        case .notRecorded?:
            WebExtensionLines(
                lines: [],
                empty: String(localized: "Install this extension again to record its errors here."),
                scheme: scheme
            )
        case .unavailable?:
            WebExtensionLines(
                lines: [],
                empty: String(localized: "Couldn\u{2019}t read the errors just now. Make sure the extension is on, then open this page again."),
                scheme: scheme
            )
        default:
            WebExtensionLines(lines: lines, empty: String(localized: "No errors so far."), scheme: scheme)
        }
        if case .entries(let entries)? = log, !entries.isEmpty {
            Button {
                Task {
                    await host.clearErrorLog(for: id)
                    log = await host.errorLog(for: id)
                }
            } label: {
                Text("Clear errors")
                    .zenFont(14, weight: .medium, design: .rounded)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var lines: [String] {
        guard case .entries(let entries)? = log else { return [] }
        return entries.map { entry in
            let time = entry.time?.formatted(date: .omitted, time: .standard)
            return ([time, entry.place].compactMap { $0 }.filter { !$0.isEmpty } + [entry.message]).joined(separator: " · ")
        }
    }
}

/// What an extension will be able to do, shown before it's installed:
/// where it comes from, its permissions and the sites it may reach.
/// Nothing is installed or granted before Install is tapped.
@available(iOS 18.4, *)
struct WebExtensionReviewView: View {
    let draft: WebExtensionDraft
    let scheme: ColorScheme
    let host: WebExtensionHost
    let install: () -> Void
    let cancel: () -> Void

    var body: some View {
        let review = draft.review
        let replaced = host.replaced(by: draft)
        let oldReview = replaced.map {
            ExtensionPermissionReview(permissions: $0.grantedPermissions, matchPatterns: $0.grantedMatchPatterns)
        }
        let added = oldReview?.added(in: review) ?? []
        NavigationStack {
            SettingsSubpage(title: "Review extension", scheme: scheme) {
                HStack(alignment: .top, spacing: 14) {
                    if let icon = draft.icon {
                        Image(uiImage: icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 48, height: 48)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: draft.name)
                            .zenFont(20, weight: .semibold, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme))
                        if let version = draft.version {
                            Text(verbatim: "v\(version)")
                                .zenFont(13, design: .rounded)
                                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                        }
                        if let summary = draft.summary, !summary.isEmpty {
                            Text(verbatim: summary)
                                .zenFont(14, design: .rounded)
                                .foregroundStyle(Palette.ink(scheme).opacity(0.75))
                                .padding(.top, 4)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let replaced {
                    Text("This updates \u{201C}\(replaced.name)\u{201D}. It keeps its switches and its data.")
                        .zenFont(14, weight: .medium, design: .rounded)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !draft.compatibility.isEmpty {
                    SettingsSection(title: "May not work here", scheme: scheme) {
                        WebExtensionLines(lines: draft.compatibility.shown(), empty: "", scheme: scheme)
                        Text("WebKit, the engine Iris uses, doesn\u{2019}t support these, so the parts of the extension that need them won\u{2019}t work. You can still install it.")
                            .zenFont(13, design: .rounded)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                }

                SettingsSection(title: "From", scheme: scheme) {
                    WebExtensionLines(
                        lines: [draft.sourceName, draft.sourceURL?.absoluteString].compactMap { $0 },
                        empty: "",
                        scheme: scheme
                    )
                }
                SettingsSection(title: "Permissions", scheme: scheme) {
                    WebExtensionLines(
                        lines: review.permissions.map { ($0.isSensitive ? "\u{26A0}\u{FE0E} " : "") + $0.title },
                        empty: String(localized: "None"),
                        scheme: scheme
                    )
                }
                SettingsSection(title: "Sites", scheme: scheme) {
                    WebExtensionLines(
                        lines: review.allSites ? [String(localized: "Every website")] : review.sites,
                        empty: String(localized: "Only the tab you\u{2019}re on, when you use it"),
                        scheme: scheme
                    )
                }
                if !review.optionalPermissions.isEmpty || !review.optionalSites.isEmpty || review.optionalAllSites {
                    SettingsSection(title: "May ask later for", scheme: scheme) {
                        WebExtensionLines(
                            lines: review.optionalPermissions.map(\.title)
                                + (review.optionalAllSites ? [String(localized: "Every website")] : review.optionalSites),
                            empty: "",
                            scheme: scheme
                        )
                    }
                }
                if replaced != nil, !added.isEmpty {
                    SettingsSection(title: "New in this version", scheme: scheme) {
                        WebExtensionLines(lines: added, empty: "", scheme: scheme)
                    }
                }
                if !draft.notes.isEmpty {
                    SettingsSection(title: "Notes", scheme: scheme) {
                        WebExtensionLines(lines: draft.notes, empty: "", scheme: scheme)
                    }
                }

                Text("An extension can read and change everything on the sites it may reach. Only install extensions you trust.")
                    .zenFont(13, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(replaced == nil ? LocalizedStringKey("Install") : LocalizedStringKey("Update"), action: install)
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
