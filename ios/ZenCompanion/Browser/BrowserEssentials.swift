import Observation
import SwiftUI

/// A page pinned to the top of the tab overview: its saved address and name.
struct BrowserEssential: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: URL
    var title: String
}

/// The browser's own Essentials, separate from Zen's synced ones. The list
/// is kept; each essential's page is not: it starts at the saved address
/// whenever it is opened after the app quit, or after its ⟳.
@MainActor
@Observable
final class BrowserEssentials {
    static let shared = BrowserEssentials()

    private(set) var items: [BrowserEssential] = []

    private static let key = "browserEssentials.items"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([BrowserEssential].self, from: data) {
            items = saved
        }
    }

    func item(_ id: UUID) -> BrowserEssential? {
        items.first { $0.id == id }
    }

    /// The essential already saved for this address, if any.
    func item(for url: URL) -> BrowserEssential? {
        items.first { Self.sameAddress($0.url, url) }
    }

    /// Room for another one (at most `EssentialsLayout.maxCount`).
    var isFull: Bool { items.count >= EssentialsLayout.maxCount }

    /// The new essential, the one already saved for this address, or nil
    /// when the list is full.
    @discardableResult
    func add(url: URL, title: String) -> BrowserEssential? {
        if let existing = item(for: url) { return existing }
        guard !isFull else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BrowserEssential(url: url, title: trimmed.isEmpty ? (url.host ?? url.absoluteString) : trimmed)
        items.append(item)
        save()
        return item
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func move(_ id: UUID, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }), items.indices.contains(index + offset) else { return }
        items.swapAt(index, index + offset)
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }

    /// The same page: scheme and a trailing slash or fragment don't count.
    private static func sameAddress(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> String {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            components?.scheme = nil
            var text = components?.string ?? url.absoluteString
            while text.hasSuffix("/") { text.removeLast() }
            return text.lowercased()
        }
        return key(a) == key(b)
    }
}

/// How the Essentials bar lays out: square-ish tiles in rows (4 across on a
/// phone, more on iPad), one row on screen at a time. The bar pages up and
/// down row by row, with a column of small squares on its right that shows
/// which row is up. At most 20 essentials: 5 rows on a phone.
enum EssentialsLayout {
    static let maxCount = 20
    static let tileHeight: CGFloat = 56
    static let gap: CGFloat = 10
    /// Inside the bar, around the row.
    static let padding: CGFloat = 10
    /// The row squares' column.
    static let indicatorWidth: CGFloat = 10
    static let cornerRadius: CGFloat = 22

    static func perRow(width: CGFloat) -> Int {
        switch width {
        case 1100...: 10
        case 850...: 8
        case 600...: 6
        default: 4
        }
    }

    static func tileWidth(width: CGFloat) -> CGFloat {
        let count = CGFloat(perRow(width: width))
        let inner = width - PageGridGeometry.sideInset * 2 - padding * 2 - indicatorWidth - gap
        return max(40, (inner - gap * (count - 1)) / count)
    }

    static var barHeight: CGFloat { tileHeight + padding * 2 }

    /// Sideways, the bar is a column: how many tiles fit in one, given the
    /// height it may take. The squares sit at its top, a row of their own.
    /// An iPhone 15 or 16 fits four (as many as a row upright), a Pro Max five.
    static func perColumn(height: CGFloat) -> Int {
        let room = height - padding * 2 - indicatorWidth - gap
        let count = Int(((room + gap) / (tileHeight + gap)).rounded(.down))
        return min(maxCount, max(1, count))
    }

    /// The tiles of one column, gaps included: one page of its scroll.
    static func columnPageHeight(perColumn: Int) -> CGFloat {
        CGFloat(perColumn) * tileHeight + CGFloat(max(0, perColumn - 1)) * gap
    }

    /// How much higher the bar sits than a full gap under the status bar.
    /// On a phone with a Dynamic Island the safe area already ends about 11
    /// points below the island, so a full gap on top of that looked twice
    /// the one between the bar and the cards.
    static func lift(topInset: CGFloat) -> CGFloat {
        PageGridGeometry.isPhone && topInset >= 59 ? 11 : 0
    }

    /// Where the bar's top edge is, on screen.
    static func top(topInset: CGFloat) -> CGFloat {
        topInset + PageGridGeometry.topGap - lift(topInset: topInset)
    }

    /// The room the bar takes above the grid; none when it isn't shown.
    /// Less its lift, so the cards keep the same gap under it.
    static func height(shown: Bool, topInset: CGFloat) -> CGFloat {
        shown ? barHeight + PageGridGeometry.topGap - lift(topInset: topInset) : 0
    }
}

/// The bar at the top of the tab overview. A tap opens the essential's
/// page; ⟳ (shown while it has one) unloads it back to its saved address.
struct EssentialsPanel: View {
    let pages: OpenPagesStore
    let width: CGFloat
    /// Sideways: the column's height, and it stands as a column on the left.
    var columnHeight: CGFloat?
    /// A tile's width in the column: the same as in the bar upright.
    var tileWidth: CGFloat = 0
    var onOpen: (BrowserEssential) -> Void

    @State private var essentials = BrowserEssentials.shared
    /// The row on screen, kept in step with the paging scroll.
    @State private var shownRow: Int? = 0
    @Environment(\.colorScheme) private var scheme

    /// A row of tiles. Its identity is its place, which stays put; the tiles
    /// inside are keyed by their essential.
    private struct Row: Identifiable {
        let id: Int
        let items: [BrowserEssential]
    }

    private var rows: [Row] { groups(of: EssentialsLayout.perRow(width: width)) }

    /// The essentials in groups of [size]: rows upright, columns sideways.
    private func groups(of size: Int) -> [Row] {
        let items = essentials.items
        return stride(from: 0, to: items.count, by: size).map { start in
            Row(id: start / size, items: Array(items[start..<min(start + size, items.count)]))
        }
    }

    var body: some View {
        if let columnHeight {
            column(height: columnHeight)
        } else {
            bar
        }
    }

    /// Sideways: one column of tiles that pages up and down, a column at a
    /// time, with the small squares across its top.
    private func column(height: CGFloat) -> some View {
        let perColumn = EssentialsLayout.perColumn(height: height)
        let columns = groups(of: perColumn)
        let pageHeight = EssentialsLayout.columnPageHeight(perColumn: perColumn)
        return VStack(spacing: EssentialsLayout.gap) {
            HStack(spacing: 4) {
                squares(count: columns.count, axis: .horizontal)
            }
            .frame(width: tileWidth, height: EssentialsLayout.indicatorWidth)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(columns) { column in
                        VStack(spacing: EssentialsLayout.gap) {
                            ForEach(column.items) { item in
                                tile(item)
                            }
                            Spacer(minLength: 0)
                        }
                        // A page is exactly what shows, so the scroll always
                        // comes to rest on a whole column.
                        .frame(width: tileWidth, height: pageHeight, alignment: .top)
                        .id(column.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $shownRow)
            .scrollDisabled(columns.count < 2)
            .frame(width: tileWidth, height: pageHeight)
        }
        .padding(EssentialsLayout.padding)
        .background { panelBackground }
        .padding(.leading, PageGridGeometry.sideInset - SidewaysLayout.edgeReach)
        .onChange(of: columns.count) { _, count in
            if let row = shownRow, row >= count { shownRow = max(0, count - 1) }
        }
    }

    /// Upright: the bar across the top, a row at a time.
    @ViewBuilder
    private var bar: some View {
        let rows = rows
        let perRow = EssentialsLayout.perRow(width: width)
        HStack(spacing: EssentialsLayout.gap) {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(spacing: EssentialsLayout.gap) {
                            ForEach(row.items) { item in
                                tile(item)
                                    // Sized from the scroll itself, so a row is
                                    // never wider than what shows: a row even a
                                    // little wider let the paging scroll rest a
                                    // few points sideways, cutting off the first tile.
                                    .containerRelativeFrame(.horizontal, count: perRow, spacing: EssentialsLayout.gap)
                            }
                            Spacer(minLength: 0)
                        }
                        .containerRelativeFrame(.horizontal, alignment: .leading)
                        .frame(height: EssentialsLayout.tileHeight)
                        .id(row.id)
                    }
                }
                .scrollTargetLayout()
            }
            // One row is exactly the bar's height: a page is a row, so the
            // scroll always comes to rest on a whole row.
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $shownRow)
            .scrollDisabled(rows.count < 2)
            .frame(height: EssentialsLayout.tileHeight)

            rowSquares(count: rows.count)
        }
        .padding(EssentialsLayout.padding)
        .background { panelBackground }
        .padding(.horizontal, PageGridGeometry.sideInset)
        .onChange(of: rows.count) { _, count in
            // A row that went away (an essential removed) leaves the last one up.
            if let row = shownRow, row >= count { shownRow = max(0, count - 1) }
        }
    }

    /// It hovers over the cards, which scroll under it: frosted, with the
    /// same tint as before on top, and a soft shadow to lift it off them.
    private var panelBackground: some View {
        let shape = RoundedRectangle(cornerRadius: EssentialsLayout.cornerRadius, style: .continuous)
        let classic = Palette.theme.isClassic
        return shape
            .fill(.regularMaterial)
            // Classic: the old grey veil. Iris: the theme's dock tint and rim.
            .overlay(shape.fill(classic
                ? Palette.ink(scheme).opacity(scheme == .dark ? 0.10 : 0.06)
                : Palette.tokens(scheme).dock.opacity(scheme == .dark ? 0.7 : 0.55)))
            .glassRim(cornerRadius: EssentialsLayout.cornerRadius)
            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 12, y: 4)
    }

    /// One small square per row; the row on screen is the filled one. A tap
    /// on a square goes to its row.
    private func rowSquares(count: Int) -> some View {
        VStack(spacing: 4) {
            squares(count: count, axis: .vertical)
        }
        .frame(width: EssentialsLayout.indicatorWidth, height: EssentialsLayout.tileHeight)
    }

    /// The squares themselves, stacked by the caller: down the bar's side
    /// upright, across the column's top sideways.
    @ViewBuilder
    private func squares(count: Int, axis: Axis) -> some View {
        if count > 1 {
            ForEach(0..<count, id: \.self) { index in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { shownRow = index }
                } label: {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Palette.ink(scheme).opacity(index == (shownRow ?? 0) ? 0.75 : 0.2))
                        .frame(width: 6, height: 6)
                        .frame(
                            width: axis == .vertical ? EssentialsLayout.indicatorWidth : 9,
                            height: axis == .vertical ? 9 : EssentialsLayout.indicatorWidth
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Row \(index + 1) of \(count)"))
            }
            .animation(.easeOut(duration: 0.15), value: shownRow)
        }
    }

    private func tile(_ item: BrowserEssential) -> some View {
        let page = pages.essentialPage(item.id)
        return EssentialTile(
            item: item,
            page: page,
            isActive: page?.id == pages.activeID,
            scheme: scheme,
            onOpen: { onOpen(item) },
            onReset: { pages.resetEssential(item.id) },
            onRemove: {
                pages.resetEssential(item.id)
                essentials.remove(item.id)
            },
            onMove: { essentials.move(item.id, by: $0) },
            isFirst: item.id == essentials.items.first?.id,
            isLast: item.id == essentials.items.last?.id
        )
    }
}

private struct EssentialTile: View {
    let item: BrowserEssential
    let page: OpenPage?
    let isActive: Bool
    let scheme: ColorScheme
    let onOpen: () -> Void
    let onReset: () -> Void
    let onRemove: () -> Void
    let onMove: (Int) -> Void
    let isFirst: Bool
    let isLast: Bool

    @State private var turns: Double = 0
    /// The favicon's main colour; nil for a grey icon, or in Classic.
    @State private var tint: Color?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Palette.liftCornerRadius, style: .continuous)
        let tinted = Palette.theme.isClassic ? nil : tint
        Button(action: onOpen) {
            ZStack {
                shape.fill(Palette.lift(scheme))
                // The Iris themes wash each tile in its site's colour.
                if let tinted {
                    shape.fill(tinted.opacity(scheme == .dark ? 0.26 : 0.16))
                    shape.strokeBorder(tinted.opacity(scheme == .dark ? 0.38 : 0.30), lineWidth: 0.75)
                }
                Favicon(urlString: item.url.absoluteString, size: 26)
            }
            // As wide as the row gives it; the row sets the width.
            .frame(maxWidth: .infinity)
            .frame(height: EssentialsLayout.tileHeight)
            .overlay {
                // The one open now: the overview's own accent, a ring.
                if isActive {
                    shape.strokeBorder(Palette.ink(scheme).opacity(0.55), lineWidth: 2)
                }
            }
            .contentShape(shape)
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .task(id: item.url) {
            tint = await FaviconTint.color(pageURL: item.url.absoluteString)
        }
        .animation(.easeOut(duration: 0.2), value: tint == nil)
        .overlay(alignment: .topTrailing) {
            if page != nil {
                Button {
                    withAnimation(.easeInOut(duration: 0.45)) { turns += 1 }
                    onReset()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Palette.ink(scheme).opacity(0.8))
                        .rotationEffect(.degrees(turns * 360))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Palette.background(scheme)))
                        .overlay(Circle().strokeBorder(Palette.ink(scheme).opacity(0.12)))
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                // Inside the tile's corner: the paging scroll clips the row.
                .padding(1)
                .accessibilityLabel(Text("Reset \(item.title)"))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: page != nil)
        .contextMenu {
            Button { onMove(-1) } label: { Label { Text("Move left") } icon: { Image(systemName: "arrow.left") } }
                .disabled(isFirst)
            Button { onMove(1) } label: { Label { Text("Move right") } icon: { Image(systemName: "arrow.right") } }
                .disabled(isLast)
            if page != nil {
                Button(action: onReset) { Label { Text("Reset to saved page") } icon: { Image(systemName: "arrow.clockwise") } }
            }
            Button(role: .destructive, action: onRemove) {
                Label { Text("Remove from Essentials") } icon: { Image(systemName: "pin.slash") }
            }
        }
        .accessibilityLabel(Text(item.title))
    }
}
