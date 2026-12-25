import SwiftUI

/// Raindrop bookmarks: collections as folders, a tap opens a bookmark as a
/// new tab, a swipe moves it to Raindrop's Trash.
struct RaindropBookmarksSheet: View {
    let onOpen: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Bindable private var raindrop = RaindropSettings.shared

    var body: some View {
        NavigationStack {
            Group {
                if raindrop.isConnected {
                    RaindropFolderList(parentID: nil, title: "Raindrop", onOpen: open)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "cloud")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(Palette.theme.isClassic ? AnyShapeStyle(.secondary) : AnyShapeStyle(Palette.accent(scheme)))
                            .frame(width: 76, height: 76)
                            .background {
                                if !Palette.theme.isClassic { Circle().fill(Palette.accentSoft(scheme)) }
                            }
                        Text("Raindrop isn't connected")
                            .font(.headline)
                        Text("Add your Raindrop test token in Settings → Raindrop.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(IrisBackground(sheet: true).ignoresSafeArea())
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("common.done") { dismiss() }
                }
            }
        }
        .task { await raindrop.refreshCollections() }
    }

    private func open(_ url: URL) {
        dismiss()
        onOpen(url)
    }
}

/// One level of the tree: the built-in folders at the top, then the
/// collections under `parentID`; inside a collection, its sub-collections
/// and then its bookmarks, newest first, 50 at a time.
private struct RaindropFolderList: View {
    /// nil for the top level.
    let parentID: Int?
    let title: String
    let onOpen: (URL) -> Void

    @Bindable private var raindrop = RaindropSettings.shared
    @State private var items: [Raindrop] = []
    @State private var page = 0
    @State private var finished = false
    @State private var loading = false
    @State private var error: String?
    @State private var query = ""
    @Environment(\.colorScheme) private var scheme

    private var iris: Bool { !Palette.theme.isClassic }

    private var subfolders: [RaindropCollection] {
        raindrop.collections.filter { $0.parentID == parentID && matches($0.title) }
    }

    private var shownItems: [Raindrop] {
        items.filter { matches($0.title) || matches($0.domain) }
    }

    private func matches(_ text: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || text.localizedCaseInsensitiveContains(needle)
    }

    var body: some View {
        List {
            if parentID == nil, iris, query.isEmpty {
                // All bookmarks and Unsorted as two cards side by side; at the
                // accessibility sizes, one above the other.
                Section {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { smartFolders }
                        VStack(spacing: 10) { smartFolders }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            if parentID == nil || !subfolders.isEmpty {
                Section {
                    if parentID == nil, !iris {
                        folderLink(id: RaindropCollection.all, title: String(localized: "All bookmarks"), symbol: "tray.full", count: nil)
                        folderLink(id: RaindropCollection.unsorted, title: "Unsorted", symbol: "tray", count: nil)
                    }
                    ForEach(subfolders) { collection in
                        folderLink(id: collection.id, title: collection.title, symbol: "folder", count: collection.count)
                    }
                } header: {
                    if iris, parentID == nil, !subfolders.isEmpty {
                        IrisSectionLabel(title: "Collections")
                            .padding(.horizontal, -18)
                    }
                }
                .listRowBackground(iris ? Palette.lift(scheme) : nil)
            }
            if parentID != nil {
                Section {
                    ForEach(shownItems) { item in
                        bookmarkRow(item)
                    }
                    if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if let error {
                        Text(verbatim: error).foregroundStyle(.red)
                    } else if finished && items.isEmpty {
                        Text("No bookmarks here").foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(iris ? Palette.lift(scheme) : nil)
            }
        }
        .scrollContentBackground(iris ? .hidden : .automatic)
        .background {
            if iris { IrisBackground(sheet: true).ignoresSafeArea() }
        }
        // At the top the list holds collections; inside one, bookmarks.
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(parentID == nil ? "Search collections" : "Search bookmarks")
        )
        // A search can hide every loaded row, so no row's appearance asks
        // for the next page: keep loading while few rows match.
        .task(id: "\(query)|\(items.count)") {
            if parentID != nil, !query.trimmingCharacters(in: .whitespaces).isEmpty, shownItems.count < 15 {
                await loadMore()
            }
        }
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayMode(.inline)
        // On the list itself: a task on a section inside a list never runs.
        .task {
            if parentID != nil, items.isEmpty { await loadMore() }
        }
    }

    private func folderLink(id: Int, title: String, symbol: String, count: Int?) -> some View {
        NavigationLink {
            RaindropFolderList(parentID: id, title: title, onOpen: onOpen)
        } label: {
            if iris {
                HStack(spacing: 12) {
                    IrisIconBadge(systemName: symbol, tint: Self.folderTints[abs(id) % Self.folderTints.count])
                    Text(verbatim: title)
                        .foregroundStyle(Palette.ink(scheme))
                    Spacer()
                    if let count {
                        Text(verbatim: "\(count)")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Palette.ink(scheme))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 2)
                            .background(Palette.accentSoft(scheme), in: Capsule())
                    }
                }
            } else {
                HStack {
                    Label(title, systemImage: symbol)
                    Spacer()
                    if let count {
                        Text(verbatim: "\(count)").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Collections cycle through these, each keeping its colour by its id.
    private static let folderTints = [
        IrisIconBadge.rose, IrisIconBadge.orchid, IrisIconBadge.sky, IrisIconBadge.emerald, IrisIconBadge.amber,
    ]

    @ViewBuilder
    private var smartFolders: some View {
        smartFolder(id: RaindropCollection.all, title: String(localized: "All bookmarks"), symbol: "tray.full",
                    tint: IrisIconBadge.orchid, from: Palette.accent(scheme), to: IrisIconBadge.indigo)
        smartFolder(id: RaindropCollection.unsorted, title: String(localized: "Unsorted"), symbol: "sparkles",
                    tint: IrisIconBadge.rose, from: Palette.accentSecondary(scheme), to: IrisIconBadge.amber)
    }

    /// One of the two cards at the top: a tinted glass card with its badge.
    private func smartFolder(id: Int, title: String, symbol: String, tint: Color, from: Color, to: Color) -> some View {
        NavigationLink {
            RaindropFolderList(parentID: id, title: title, onOpen: onOpen)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                IrisIconBadge(systemName: symbol, tint: tint, side: 32)
                Spacer(minLength: 16)
                Text(verbatim: title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Palette.ink(scheme))
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
            .background(
                LinearGradient(colors: [from.opacity(0.24), to.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
            .glassRim(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressedButtonStyle())
    }

    private func bookmarkRow(_ item: Raindrop) -> some View {
        Button {
            onOpen(item.link)
        } label: {
            HStack(spacing: 12) {
                Favicon(urlString: item.link.absoluteString, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: item.title)
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                    Text(verbatim: item.domain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .swipeActions {
            Button(role: .destructive) {
                Task { await remove(item) }
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
        .onAppear {
            if item.id == shownItems.last?.id { Task { await loadMore() } }
        }
    }

    private func loadMore() async {
        guard let parentID, !loading, !finished else { return }
        loading = true
        error = nil
        do {
            let next = try await RaindropAPI.raindrops(in: parentID, page: page)
            items += next.filter { new in !items.contains { $0.id == new.id } }
            page += 1
            finished = next.count < 50
        } catch is CancellationError {
            // A newer search took over; it loads the page itself.
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func remove(_ item: Raindrop) async {
        do {
            try await RaindropAPI.remove(item.id)
            items.removeAll { $0.id == item.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
