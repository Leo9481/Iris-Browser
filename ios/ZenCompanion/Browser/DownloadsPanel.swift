import QuickLook
import SwiftUI
import UIKit

/// Every download: the ones running (live progress, speed and time left,
/// pause, resume, stop a recording), the ones waiting their turn, and the
/// saved ones (open, share, show in Files). The download manager's list is
/// kept between launches; files WebKit saved itself (plain HTTP, files a page
/// builds) show until the app quits.
struct DownloadsPanel: View {
    /// Opens an address in a new tab: a download's source page.
    var onOpenPage: ((URL) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var manager = DownloadManager.shared
    @State private var downloads = BrowserDownloads.shared
    @State private var folder = BrowserDownloadFolder.shared
    @State private var preview: URL?
    @State private var addingLinks = false
    /// Saved files outside the app's folder, opened while the panel is up so
    /// Open and Share can read them.
    @State private var opened: [URL] = []
    @State private var resolved: [UUID: URL] = [:]

    private var webKitTasks: [BrowserDownloadTask] { downloads.tasks.reversed() }

    // The panel itself reads only the manager's summary, which changes with
    // a download's state. The list reads the items, which change with every
    // byte, so only the list redraws as files arrive.
    var body: some View {
        NavigationStack {
            Group {
                if manager.summary.isEmpty && webKitTasks.isEmpty {
                    empty
                } else {
                    list
                }
            }
            .navigationTitle(Text("Downloads"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                Text("Saving to: \(saveToText)  \u{00B7}  Change in Settings \u{203A} Downloads")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .quickLookPreview($preview)
        .sheet(isPresented: $addingLinks) { AddLinksSheet() }
        .onAppear(perform: openScopes)
        .onChange(of: manager.summary.endedCount) { _, _ in openScopes() }
        .onChange(of: downloads.scopedCount) { _, _ in openScopes() }
        .onDisappear(perform: closeScopes)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button { dismiss() } label: { Text("Done") }
        }
        ToolbarItemGroup(placement: .cancellationAction) {
            Button {
                addingLinks = true
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(Text("Add links"))
            Menu {
                Button { manager.pauseAll() } label: {
                    Label { Text("Pause all") } icon: { Image(systemName: "pause.circle") }
                }
                .disabled(!manager.summary.canPause)
                Button { manager.resumeAll() } label: {
                    Label { Text("Resume all") } icon: { Image(systemName: "play.circle") }
                }
                .disabled(!manager.summary.canResume)
                Button(role: .destructive) {
                    manager.clearFinished()
                    downloads.clearFinished()
                } label: {
                    Label { Text("Clear finished") } icon: { Image(systemName: "checkmark.circle") }
                }
                .disabled(!manager.summary.hasSaved && !webKitTasks.contains { !$0.isActive })
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(Text("More"))
        }
    }

    private var list: some View {
        DownloadsPanelList(webKitTasks: webKitTasks, resolved: resolved, preview: $preview, onOpenPage: onOpenPage)
    }

    // MARK: - Files

    private func openScopes() {
        for item in manager.items where item.state == .saved && resolved[item.id] == nil {
            guard let access = manager.savedFile(item) else { continue }
            resolved[item.id] = access.file
            if let scope = access.scope { opened.append(scope) }
        }
        for url in downloads.tasks.compactMap(\.scopeURL) where !opened.contains(url) {
            if url.startAccessingSecurityScopedResource() { opened.append(url) }
        }
    }

    private var saveToText: String {
        switch folder.choice {
        case .appFolder: String(localized: "\(BrowserDownloadFolder.appFolderName)\u{2019}s folder")
        case .picked: folder.pickedName ?? String(localized: "your folder")
        case .ask: String(localized: "ask every time")
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label { Text("No downloads yet") } icon: { Image(systemName: "arrow.down.circle") }
        } description: {
            Text("Files you download show here. Tap + to add links, or open the menu on a page to find its videos and file links.")
        } actions: {
            Button { addingLinks = true } label: { Text("Add links") }
                .buttonStyle(.bordered)
        }
    }

    private func closeScopes() {
        for url in opened { url.stopAccessingSecurityScopedResource() }
        opened = []
        resolved = [:]
    }

    /// Files, open at the folder that holds the file.
    static func showInFiles(_ file: URL) {
        let folder = file.deletingLastPathComponent().path
        let path = folder.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? folder
        if let url = URL(string: "shareddocuments://" + path) {
            UIApplication.shared.open(url)
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "doc.richtext"
        case "jpg", "jpeg", "png", "gif", "heic", "webp": "photo"
        case "mp4", "mov", "m4v", "webm", "ts", "mkv": "film"
        case "mp3", "m4a", "wav", "aac", "flac": "music.note"
        case "zip", "rar", "7z", "gz", "tar": "doc.zipper"
        case "txt", "md", "rtf": "doc.text"
        case "conf": "lock.shield"
        default: "doc"
        }
    }
}

// MARK: - The list

/// The panel's list: the one part that reads every download, so it alone
/// redraws as bytes arrive.
private struct DownloadsPanelList: View {
    let webKitTasks: [BrowserDownloadTask]
    let resolved: [UUID: URL]
    @Binding var preview: URL?
    var onOpenPage: ((URL) -> Void)?

    @State private var manager = DownloadManager.shared

    private var active: [DownloadItem] { manager.items.filter(\.isActive) }
    private var ended: [DownloadItem] { manager.items.filter { !$0.isActive } }

    var body: some View {
        List {
            if !active.isEmpty || webKitTasks.contains(where: \.isActive) {
                Section {
                    ForEach(active) { item in
                        DownloadRow(
                            item: item,
                            speed: manager.speeds[item.id] ?? 0,
                            fileURL: nil,
                            onOpen: { _ in },
                            onOpenPage: onOpenPage
                        )
                    }
                    ForEach(webKitTasks.filter(\.isActive)) { task in
                        WebKitDownloadRow(task: task, preview: $preview)
                    }
                } header: {
                    Text("In progress")
                }
            }
            if !ended.isEmpty || webKitTasks.contains(where: { !$0.isActive }) {
                Section {
                    ForEach(ended) { item in
                        DownloadRow(
                            item: item,
                            speed: 0,
                            fileURL: resolved[item.id] ?? item.savedURL,
                            onOpen: { preview = $0 },
                            onOpenPage: onOpenPage
                        )
                    }
                    ForEach(webKitTasks.filter { !$0.isActive }) { task in
                        WebKitDownloadRow(task: task, preview: $preview)
                    }
                } header: {
                    Text("Finished")
                } footer: {
                    if #available(iOS 26.0, *) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Unfinished downloads pick up where they left off, even after Iris quits. They keep going after you leave the app, with their progress on the Lock Screen; if iOS stops them, they resume when you come back. Removing a finished download from the list keeps the file.")
                            if let problem = DownloadBackgroundTask.shared.problem {
                                Text("iOS didn\u{2019}t allow downloads to keep going in the background: \(problem)")
                            }
                        }
                    } else {
                        Text("Unfinished downloads pick up where they left off, even after Iris quits. Leaving the app pauses them after a short while; they resume when you come back. Removing a finished download from the list keeps the file.")
                    }
                }
            }
        }
    }
}

// MARK: - A manager download

/// One download of the manager. Gets its item and speed as values, so a
/// tick redraws only the rows whose numbers changed.
private struct DownloadRow: View {
    let item: DownloadItem
    let speed: Double
    let fileURL: URL?
    let onOpen: (URL) -> Void
    let onOpenPage: ((URL) -> Void)?

    private var manager: DownloadManager { DownloadManager.shared }
    private var canOpen: Bool { item.state == .saved && fileURL != nil }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(item.kind == .live && item.state == .running ? Color.red : .secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: item.fileName)
                        .font(.body)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let quality = item.quality {
                        Text(verbatim: quality)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().strokeBorder(.secondary.opacity(0.5)))
                    }
                }
                detail
            }
            Spacer(minLength: 4)
            control
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if canOpen, let fileURL { onOpen(fileURL) }
        }
        // One element for VoiceOver, with the row's buttons as its actions.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(canOpen ? .isButton : [])
        .accessibilityAction {
            if canOpen, let fileURL { onOpen(fileURL) }
        }
        .accessibilityActions { menu }
        .contextMenu { menu }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                manager.remove(item.id)
            } label: {
                if item.isActive {
                    Label { Text("Cancel") } icon: { Image(systemName: "xmark") }
                } else {
                    Label { Text("Remove") } icon: { Image(systemName: "minus.circle") }
                }
            }
        }
        .swipeActions(edge: .leading) {
            if canOpen, let fileURL {
                ShareLink(item: fileURL) { Label { Text("Share") } icon: { Image(systemName: "square.and.arrow.up") } }
                    .tint(.blue)
            } else if item.state == .running, item.kind != .live {
                Button { manager.pause(item.id) } label: {
                    Label { Text("Pause") } icon: { Image(systemName: "pause") }
                }
                .tint(.orange)
            } else if item.state == .paused || item.state == .failed {
                Button { manager.resume(item.id) } label: {
                    Label { Text("Resume") } icon: { Image(systemName: "play") }
                }
                .tint(.green)
            }
        }
    }

    private var symbol: String {
        if item.kind == .live { return "dot.radiowaves.left.and.right" }
        return DownloadsPanel.symbol(for: item.fileName)
    }

    @ViewBuilder
    private var detail: some View {
        switch item.state {
        case .running:
            VStack(alignment: .leading, spacing: 4) {
                if item.kind == .live {
                    Text(verbatim: liveRecordingLine)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .monospacedDigit()
                } else {
                    if let fraction = item.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(verbatim: DownloadFormat.liveLine(item, speed: speed))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        case .queued:
            Text("Waiting for its turn\u{2026}")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .paused:
            Text(verbatim: pausedLine)
                .font(.caption)
                .foregroundStyle(item.failure == nil ? Color.secondary : .orange)
                .monospacedDigit()
        case .finishing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(item.kind == .file ? "Saving\u{2026}" : "Putting the video together\u{2026}")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .saved:
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: [
                    item.bytesReceived > 0 ? DownloadFormat.size(item.bytesReceived) : nil,
                    item.folderName.map { String(localized: "in \($0)") },
                ].compactMap { $0 }.joined(separator: " \u{00B7} "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let note = item.note, item.kind != .live {
                    Text(verbatim: note)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        case .failed:
            Text(verbatim: item.failure ?? String(localized: "Failed"))
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private var liveRecordingLine: String {
        var parts = [String(localized: "Recording \(item.note ?? "0:00")"), DownloadFormat.size(item.bytesReceived)]
        if speed > 0 { parts.append(DownloadFormat.speed(speed)) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var pausedLine: String {
        if let failure = item.failure { return failure }
        var parts = [String(localized: "Paused")]
        if item.bytesReceived > 0 {
            parts.append(DownloadFormat.progress(received: item.bytesReceived, total: item.totalBytes))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    @ViewBuilder
    private var control: some View {
        switch item.state {
        case .running where item.kind == .live:
            HStack(spacing: 0) {
                iconButton("square.and.arrow.down.fill", label: "Save so far") { manager.saveAndKeepRecording(item.id) }
                iconButton("stop.circle.fill", label: "Stop and save", tint: .red) { manager.stopRecording(item.id) }
            }
        case .running, .queued:
            iconButton("pause.circle.fill", label: "Pause") { manager.pause(item.id) }
        case .paused:
            iconButton("play.circle.fill", label: "Resume") { manager.resume(item.id) }
        case .failed:
            iconButton("arrow.clockwise.circle.fill", label: "Try again") { manager.resume(item.id) }
        case .saved:
            if let fileURL {
                iconButton("folder", label: "Show in Files") { DownloadsPanel.showInFiles(fileURL) }
            }
        case .finishing:
            EmptyView()
        }
    }

    private func iconButton(_ symbol: String, label: LocalizedStringKey, tint: Color = .secondary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 24))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(label))
    }

    @ViewBuilder
    private var menu: some View {
        if canOpen, let fileURL {
            Button { onOpen(fileURL) } label: { Label { Text("Open") } icon: { Image(systemName: "eye") } }
            ShareLink(item: fileURL) { Label { Text("Share") } icon: { Image(systemName: "square.and.arrow.up") } }
            Button { DownloadsPanel.showInFiles(fileURL) } label: { Label { Text("Show in Files") } icon: { Image(systemName: "folder") } }
        }
        switch item.state {
        case .running where item.kind == .live:
            Button { manager.saveAndKeepRecording(item.id) } label: {
                Label { Text("Save so far") } icon: { Image(systemName: "square.and.arrow.down") }
            }
            Button { manager.stopRecording(item.id) } label: {
                Label { Text("Stop and save") } icon: { Image(systemName: "stop.circle") }
            }
        case .running, .queued:
            Button { manager.pause(item.id) } label: { Label { Text("Pause") } icon: { Image(systemName: "pause") } }
        case .paused, .failed:
            Button { manager.resume(item.id) } label: { Label { Text("Resume") } icon: { Image(systemName: "play") } }
        default:
            EmptyView()
        }
        if item.kind == .stream, item.isActive, item.segmentsDone > 0 {
            Button { manager.saveDownloadedPart(item.id) } label: {
                Label { Text("Save what\u{2019}s downloaded") } icon: { Image(systemName: "square.and.arrow.down") }
            }
        }
        Button { UIPasteboard.general.url = item.url } label: {
            Label { Text("Copy link") } icon: { Image(systemName: "doc.on.doc") }
        }
        if let page = item.pageURL, let onOpenPage {
            Button { onOpenPage(page) } label: {
                Label { Text("Open source page") } icon: { Image(systemName: "safari") }
            }
        }
        Button(role: .destructive) { manager.remove(item.id) } label: {
            if item.isActive {
                Label { Text("Cancel download") } icon: { Image(systemName: "xmark.circle") }
            } else {
                Label { Text("Remove from list") } icon: { Image(systemName: "minus.circle") }
            }
        }
    }
}

// MARK: - A WebKit download

/// A file WebKit fetched itself (plain HTTP, or one a page built).
private struct WebKitDownloadRow: View {
    let task: BrowserDownloadTask
    @Binding var preview: URL?

    private var canOpen: Bool { task.stage == .saved && task.fileURL != nil }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: DownloadsPanel.symbol(for: task.fileName))
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: task.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail
            }
            Spacer(minLength: 4)
            if task.stage == .fetching {
                Button {
                    BrowserDownloads.shared.cancel(taskIDs: [task.id])
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("browser.download.cancel"))
            } else if canOpen, let url = task.fileURL {
                Button { DownloadsPanel.showInFiles(url) } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Show in Files"))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { if canOpen { preview = task.fileURL } }
        .accessibilityAddTraits(canOpen ? .isButton : [])
        .contextMenu {
            if canOpen, let url = task.fileURL {
                Button { preview = url } label: { Label { Text("Open") } icon: { Image(systemName: "eye") } }
                ShareLink(item: url) { Label { Text("Share") } icon: { Image(systemName: "square.and.arrow.up") } }
            }
            if !task.isActive {
                Button(role: .destructive) { BrowserDownloads.shared.removeFromList(task.id) } label: {
                    Label { Text("Remove from list") } icon: { Image(systemName: "minus.circle") }
                }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch task.stage {
        case .fetching:
            VStack(alignment: .leading, spacing: 4) {
                if let fraction = task.fraction { ProgressView(value: fraction) }
                Text(verbatim: DownloadFormat.progress(received: task.bytesReceived, total: task.totalBytes))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        case .choosingFolder:
            Text("Waiting for a folder\u{2026}")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .saved:
            Text(verbatim: [task.totalBytes > 0 ? DownloadFormat.size(task.totalBytes) : nil,
                            task.folderName.map { String(localized: "in \($0)") }]
                .compactMap { $0 }.joined(separator: " \u{00B7} "))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let reason):
            Text(verbatim: reason ?? String(localized: "Failed"))
                .font(.caption)
                .foregroundStyle(.red)
        }
    }
}
