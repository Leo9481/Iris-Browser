import SwiftUI
import UniformTypeIdentifiers

/// Settings › Userscripts: the installed scripts with a switch each, and
/// ways to add more (a link, a file) or update them.
struct UserScriptSettingsPage: View {
    let scheme: ColorScheme

    private let store = UserScriptStore.shared
    @State private var link = ""
    @State private var working = false
    @State private var message: String?
    @State private var importing = false
    @State private var review: UserScriptDraft?

    var body: some View {
        SettingsSubpage(title: "Userscripts", scheme: scheme) {
            SettingsSection(title: "Installed", scheme: scheme) {
                if store.scripts.isEmpty {
                    Text("No userscripts yet. Open a script\u{2019}s page on greasyfork.org and tap Install, or add one below.")
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .liftCard(scheme)
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.scripts) { script in
                            if script.id != store.scripts.first?.id {
                                SettingsHairline(scheme: scheme)
                            }
                            UserScriptRow(script: script, scheme: scheme)
                        }
                    }
                    .liftCard(scheme)
                }
            }

            SettingsSection(title: "Add", scheme: scheme) {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "link")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                            .frame(width: 20)
                        TextField("Link to a .user.js file", text: $link)
                            .zenFont(16, design: .rounded)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit(addFromLink)
                        Button("Add", action: addFromLink)
                            .zenFont(16, weight: .semibold, design: .rounded)
                            .foregroundStyle(Palette.coral(scheme))
                            .disabled(URL(string: link.trimmingCharacters(in: .whitespaces))?.host == nil || working)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)

                    SettingsHairline(scheme: scheme)

                    Button {
                        importing = true
                    } label: {
                        SettingsRow(title: "Import a file", systemImage: "doc.badge.plus", scheme: scheme) { EmptyView() }
                        .settingsAnchor("import_userscript")
                    }
                    .buttonStyle(PressedButtonStyle())

                    if !store.scripts.isEmpty {
                        SettingsHairline(scheme: scheme)
                        Button(action: updateAll) {
                            SettingsRow(title: "Check for updates", systemImage: "arrow.triangle.2.circlepath", scheme: scheme) {
                                if working { ProgressView() }
                            }
                            .settingsAnchor("update_userscripts")
                        }
                        .buttonStyle(PressedButtonStyle())
                        .disabled(working)
                    }
                }
                .liftCard(scheme)
            }

            if let message {
                Text(verbatim: message)
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("Userscripts are small programs that change how websites look and work, like in Tampermonkey. Only install scripts you trust: a script can read and change everything on the sites it runs on. Changes apply from the next page load.")
                .zenFont(13, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.javaScript, .plainText]) { result in
            guard case .success(let url) = result else { return }
            importFile(url)
        }
        .sheet(item: $review) { draft in
            UserScriptReviewView(draft: draft, scheme: scheme) {
                review = nil
                install(draft)
            } cancel: {
                review = nil
            }
        }
    }

    private func addFromLink() {
        let text = link.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: text), url.host != nil, !working else { return }
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                review = try await UserScriptStore.draft(from: url)
                link = ""
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let source = String(data: data, encoding: .utf8) else {
            message = String(localized: "Couldn\u{2019}t read that file.")
            return
        }
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                review = try UserScriptStore.draft(source: source, url: nil)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func install(_ draft: UserScriptDraft) {
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                let script = try await store.install(draft)
                message = String(localized: "\u{201C}\(script.metadata.displayName(language: AppLanguage.current))\u{201D} installed.")
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func updateAll() {
        working = true
        message = nil
        Task {
            let result = await store.updateAll()
            working = false
            var lines: [String] = [
                result.updated == 0
                    ? String(localized: "Every userscript is up to date.")
                    : String(localized: "Updated \(result.updated) userscripts.")
            ]
            if !result.needReview.isEmpty {
                let names = result.needReview.formatted(.list(type: .and))
                lines.append(String(localized: "New versions of \(names) ask for more. Open each one and tap Check for update to review it."))
            }
            message = lines.joined(separator: "\n")
        }
    }
}

/// One script in the list: its name and version, its switch, and a way in
/// to its details.
private struct UserScriptRow: View {
    let script: UserScript
    let scheme: ColorScheme

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink {
                UserScriptDetailPage(id: script.id, scheme: scheme)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "curlybraces")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: script.metadata.displayName(language: AppLanguage.current))
                            .zenFont(16, weight: .medium, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme))
                            .lineLimit(2)
                        if let version = script.metadata.version {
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

            Toggle("Run this script", isOn: Binding(
                get: { UserScriptStore.shared.script(script.id)?.enabled ?? false },
                set: { UserScriptStore.shared.setEnabled($0, for: script.id) }
            ))
            .labelsHidden()
            .tint(Palette.coral(scheme))
            .accessibilityLabel(Text(verbatim: script.metadata.displayName(language: AppLanguage.current)))
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 62)
    }
}

/// One script: what it is, where it runs, what it may do, its code, and
/// its update and delete buttons.
private struct UserScriptDetailPage: View {
    let id: UUID
    let scheme: ColorScheme

    private let store = UserScriptStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    @State private var updating = false
    @State private var message: String?
    @State private var review: UserScriptDraft?

    var body: some View {
        if let script = store.script(id) {
            content(script)
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }

    private func content(_ script: UserScript) -> some View {
        let metadata = script.metadata
        let language = AppLanguage.current
        return SettingsSubpage(title: "Userscript", scheme: scheme) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: metadata.displayName(language: language))
                    .zenFont(20, weight: .semibold, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme))
                let byline = [metadata.version.map { "v\($0)" }, metadata.author].compactMap { $0 }.joined(separator: " · ")
                if !byline.isEmpty {
                    Text(verbatim: byline)
                        .zenFont(13, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                }
                if let description = metadata.displayDescription(language: language) {
                    Text(verbatim: description)
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.75))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 0) {
                SettingsToggleRow(
                    title: "Run this script",
                    systemImage: "power",
                    scheme: scheme,
                    isOn: Binding(
                        get: { store.script(id)?.enabled ?? false },
                        set: { store.setEnabled($0, for: id) }
                    )
                )
                SettingsHairline(scheme: scheme)
                SettingsToggleRow(
                    title: "Run in private tabs",
                    systemImage: "eyeglasses",
                    scheme: scheme,
                    subtitle: "What it saves there is forgotten",
                    isOn: Binding(
                        get: { store.script(id)?.runsInPrivateTabs ?? false },
                        set: { store.setRunsInPrivateTabs($0, for: id) }
                    )
                )
            }
            .liftCard(scheme)

            SettingsSection(title: "Runs on", scheme: scheme) {
                rulesCard(metadata.matches + metadata.includes, empty: String(localized: "Every website"))
            }
            if !metadata.excludes.isEmpty {
                SettingsSection(title: "Not on", scheme: scheme) {
                    rulesCard(metadata.excludes, empty: "")
                }
            }
            SettingsSection(title: "Permissions", scheme: scheme) {
                let grants = metadata.grants.filter { $0 != "none" }
                rulesCard(
                    grants + metadata.connects.map { "@connect \($0)" },
                    empty: String(localized: "None: it runs as part of the page")
                )
            }

            VStack(spacing: 0) {
                NavigationLink {
                    UserScriptCodePage(source: script.source, scheme: scheme)
                } label: {
                    SettingsRow(title: "Show code", systemImage: "chevron.left.forwardslash.chevron.right", scheme: scheme) {
                        SettingsChevron(scheme: scheme)
                    }
                }
                .buttonStyle(PressedButtonStyle())

                if metadata.updateSource != nil || script.installURL != nil {
                    SettingsHairline(scheme: scheme)
                    Button(action: update) {
                        SettingsRow(title: "Check for update", systemImage: "arrow.triangle.2.circlepath", scheme: scheme) {
                            if updating { ProgressView() }
                        }
                    }
                    .buttonStyle(PressedButtonStyle())
                    .disabled(updating)
                }

                SettingsHairline(scheme: scheme)
                Button {
                    confirmingDelete = true
                } label: {
                    SettingsRow(title: "Delete", systemImage: "trash", scheme: scheme, color: .red) { EmptyView() }
                }
                .buttonStyle(PressedButtonStyle())
                // On the button, so on iPad the question points at it.
                .confirmationDialog(
                    Text("Delete \u{201C}\(metadata.displayName(language: language))\u{201D}?"),
                    isPresented: $confirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { store.delete(id) }
                } message: {
                    Text("The script and the values it saved are removed.")
                }
            }
            .liftCard(scheme)

            if let message {
                Text(verbatim: message)
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let source = script.installURL ?? metadata.homepage {
                Text(verbatim: source.absoluteString)
                    .zenFont(12, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.45))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(item: $review) { draft in
            UserScriptReviewView(draft: draft, scheme: scheme) {
                review = nil
                installUpdate(draft)
            } cancel: {
                review = nil
            }
        }
    }

    private func rulesCard(_ lines: [String], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if lines.isEmpty {
                Text(verbatim: empty)
                    .zenFont(14, design: .rounded)
                    .foregroundStyle(Palette.ink(scheme).opacity(0.7))
            } else {
                UserScriptLines(lines: lines, scheme: scheme)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .liftCard(scheme)
    }

    private func update() {
        updating = true
        message = nil
        Task {
            defer { updating = false }
            do {
                switch try await store.update(id) {
                case .updated: message = String(localized: "Updated to the latest version.")
                case .upToDate: message = String(localized: "Already the latest version.")
                case .needsReview(let draft, _): review = draft
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func installUpdate(_ draft: UserScriptDraft) {
        updating = true
        Task {
            defer { updating = false }
            do {
                try await store.install(draft)
                message = String(localized: "Updated to the latest version.")
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

/// A list of rules, permissions or sites, one per line. One text rather
/// than a row each: the lines can repeat, so they have nothing stable to
/// tell them apart by.
private struct UserScriptLines: View {
    let lines: [String]
    let scheme: ColorScheme

    var body: some View {
        Text(verbatim: lines.joined(separator: "\n"))
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(Palette.ink(scheme).opacity(0.8))
            .lineSpacing(6)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A script's code, to read and copy. Long scripts run to thousands of
/// lines, so the code is laid out in pieces as they scroll into view
/// rather than as one huge text.
private struct UserScriptCodePage: View {
    let source: String
    let scheme: ColorScheme

    /// Some lines of the code; `id` is the number of its first line.
    private struct Piece: Identifiable {
        let id: Int
        let text: String
    }

    /// Split here rather than in an initializer: the page is created each
    /// time the script's page redraws, but drawn only once it's open.
    private var pieces: [Piece] {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        let size = 80
        return stride(from: 0, to: lines.count, by: size).map { start in
            Piece(id: start, text: lines[start..<min(start + size, lines.count)].joined(separator: "\n"))
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(pieces) { piece in
                    Text(verbatim: piece.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Palette.ink(scheme))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        }
        .background(Palette.background(scheme).ignoresSafeArea())
        .navigationTitle(Text("Code"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// What a script will do, shown before it's installed or updated: where it
/// comes from, where it runs, what it may use and reach, and what code it
/// pulls in. Installing happens only from here.
struct UserScriptReviewView: View {
    let draft: UserScriptDraft
    let scheme: ColorScheme
    let install: () -> Void
    let cancel: () -> Void

    var body: some View {
        let metadata = draft.metadata
        let language = AppLanguage.current
        let replaced = UserScriptStore.shared.replaced(by: draft)
        let otherSite = replaced.map { !$0.isSameScript(as: metadata, from: draft.url) } ?? false
        let added = replaced.map { $0.metadata.addedPermissions(in: metadata) } ?? []
        NavigationStack {
            SettingsSubpage(title: "Review userscript", scheme: scheme) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: metadata.displayName(language: language))
                        .zenFont(20, weight: .semibold, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme))
                    let byline = [metadata.version.map { "v\($0)" }, metadata.author].compactMap { $0 }.joined(separator: " · ")
                    if !byline.isEmpty {
                        Text(verbatim: byline)
                            .zenFont(13, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.55))
                    }
                    if let description = metadata.displayDescription(language: language) {
                        Text(verbatim: description)
                            .zenFont(14, design: .rounded)
                            .foregroundStyle(Palette.ink(scheme).opacity(0.75))
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if otherSite, let replaced {
                    Text("This replaces \u{201C}\(replaced.metadata.displayName(language: language))\u{201D}, which came from another site. What it saved is cleared.")
                        .zenFont(14, weight: .medium, design: .rounded)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                section("From", [draft.url?.host ?? String(localized: "A file on this device")])
                section("Runs on", metadata.matches + metadata.includes, empty: String(localized: "Every website"))
                if !metadata.excludes.isEmpty {
                    section("Not on", metadata.excludes)
                }
                section(
                    "Permissions",
                    metadata.grants.filter { $0 != "none" },
                    empty: String(localized: "None: it runs as part of the page")
                )
                if !metadata.connects.isEmpty {
                    section("Can contact", metadata.connects)
                } else if metadata.hasGrant(UserScriptBridge.grantsByOperation["xhr"] ?? []) {
                    section("Can contact", [String(localized: "Any public website")])
                }
                if !metadata.requires.isEmpty {
                    section("Loads code from", metadata.requires.map { $0.host ?? $0.absoluteString })
                }
                if replaced != nil, !added.isEmpty {
                    section("New in this version", added)
                }

                Text("A userscript can read and change everything on the sites it runs on. Only install scripts you trust.")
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

    private func section(_ title: LocalizedStringKey, _ lines: [String], empty: String = "") -> some View {
        SettingsSection(title: title, scheme: scheme) {
            VStack(alignment: .leading, spacing: 6) {
                if lines.isEmpty {
                    Text(verbatim: empty)
                        .zenFont(14, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.7))
                } else {
                    UserScriptLines(lines: lines, scheme: scheme)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .liftCard(scheme)
        }
    }
}
