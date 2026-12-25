import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// How round this display's corners are. Apple has no public API for it, so
/// the values come by panel height; only home-button phones and unknown panels
/// fall through to square.
///
/// Read from the scene's current screen every time: iPhone Duo moves the app
/// between its outer and inner display while it runs, and the two panels are
/// rounded differently.
@MainActor
enum DisplayCorners {
    static var radius: CGFloat {
        guard let screen = currentScreen else { return 0 }
        if screen.traitCollection.userInterfaceIdiom == .pad { return 18 }
        switch Int(max(screen.nativeBounds.width, screen.nativeBounds.height)) {
        case 2622, 2736, 2868: return 62
        case 2556, 2796: return 55
        // iPhone Duo inner display. Its outer display rounds only the
        // camera side this much (the hinge side barely at all); the larger
        // value is used, since a card has one radius for all four corners.
        case 2853: return 44.8
        case 2034: return 49.5
        case 2778: return 53.33
        case 2532: return 47.33
        case 2340: return 44
        case 1792: return 41.5
        case 2436, 2688: return 39
        default: return 0
        }
    }

    /// The screen the foreground scene is on, not `UIScreen.main`, which a
    /// two-display iPhone cannot answer.
    private static var currentScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
    }
}

/// Where Safari-style grid cards sit, as one pure calculation, so the page can
/// land exactly on its card (and grow back out of it) without measuring
/// anything. The browser and the overview both use it with the same scroll.
///
/// A card is the page alone, without the status bar's strip above it, in the
/// page's own proportions, with its title under it.
struct PageGridGeometry: Equatable {
    let screen: CGSize
    let count: Int
    /// The status bar's height: the page starts below it, and so does a card
    /// grown back to the page.
    var topInset: CGFloat = 0
    /// The overview's buttons at the bottom; the last row scrolls clear of them.
    var bottomClearance: CGFloat = 0
    /// The Essentials panel above the cards; zero without it.
    var essentialsHeight: CGFloat = 0
    /// An iPhone Duo's vertical fold, if the grid has one across it.
    var fold: GridFold?
    /// Room kept beside the cards, past the usual margin: an iPhone held
    /// sideways has the Essentials column on the left and the buttons on
    /// the right (see `SidewaysLayout`).
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    /// A set number of columns, instead of one chosen by the width.
    var fixedColumns: Int?

    /// A card is at most this much taller than wide, as in Safari: it shows
    /// the top of the page rather than the whole of a tall phone screen.
    static let cardAspectCap: CGFloat = 1.45

    static let sideInset: CGFloat = 16
    static let gutter: CGFloat = 14
    /// Room under each card for its icon and title.
    static let titleHeight: CGFloat = 28
    static let rowGap: CGFloat = 12
    static let topGap: CGFloat = 14

    /// A card's corners: the display's curve, scaled with the card.
    @MainActor static var cornerRadius: CGFloat { max(14, DisplayCorners.radius * 0.42) }
    /// A tapped card growing back into its page.
    static let openMotion = Animation.spring(duration: 0.4, bounce: 0)

    /// Two columns on a phone, more as the window widens: three for an iPad
    /// in Split View, four for one in portrait, five in landscape. A phone
    /// this wide is an iPhone Duo open on its inner display, whose fold runs
    /// down the middle: it gets an even count, so the middle gutter, not a
    /// card, lies on the fold (Apple's guidance for card grids).
    var columns: Int {
        if let fixedColumns { return fixedColumns }
        let count: Int
        switch screen.width {
        case 1100...: count = 5
        case 850...: count = 4
        case 600...: count = 3
        default: count = 2
        }
        // A fold, even an inactive one, gets an even count; so does a phone
        // this wide, whose fold the system doesn't report (before iOS 27.1).
        guard fold != nil || Self.isPhone, count % 2 == 1 else { return count }
        return count + 1
    }

    /// While the fold is active: where each side's columns start and how
    /// wide a card is, the gap over the fold. Nil otherwise.
    private var foldedColumns: (leadingX: CGFloat, trailingX: CGFloat, width: CGFloat)? {
        guard let fold, fold.isActive else { return nil }
        let half = CGFloat(columns / 2)
        let leadingEnd = fold.minX - Self.gutter / 2
        let trailingStart = fold.maxX + Self.gutter / 2
        let leading = leadingEnd - Self.sideInset
        let trailing = screen.width - Self.sideInset - trailingStart
        // The same size on both sides, so rows still line up; each side keeps
        // its own margin when the fold is off centre.
        let width = max(1, (min(leading, trailing) - Self.gutter * (half - 1)) / half)
        let leadingSpan = width * half + Self.gutter * (half - 1)
        return (leadingEnd - leadingSpan, trailingStart, width)
    }

    /// A phone, not an iPad: a hardware question (does a wide window mean a
    /// fold?), which no size class answers. Set once at launch.
    nonisolated(unsafe) static var isPhone = false

    /// The part of the screen the page fills.
    var pageHeight: CGFloat { max(0, screen.height - topInset) }

    var cardSize: CGSize {
        let columns = CGFloat(columns)
        let span = screen.width - Self.sideInset * 2 - leadingInset - trailingInset
        let width = foldedColumns?.width
            ?? max(1, (span - Self.gutter * (columns - 1)) / columns)
        let aspect = min(pageHeight / max(screen.width, 1), Self.cardAspectCap)
        return CGSize(width: width, height: width * aspect)
    }

    var rowHeight: CGFloat { cardSize.height + Self.titleHeight + Self.rowGap }
    private var contentTop: CGFloat { topInset + Self.topGap + essentialsHeight }
    private var rows: Int { (count + columns - 1) / columns }
    var contentHeight: CGFloat { contentTop + CGFloat(rows) * rowHeight + bottomClearance }
    var maxScroll: CGFloat { max(0, contentHeight - screen.height) }

    /// The card's frame on screen, with the grid scrolled by `scroll`.
    func frame(index: Int, scroll: CGFloat) -> CGRect {
        let row = index / columns
        let column = index % columns
        let size = cardSize
        return CGRect(
            x: columnX(column, width: size.width),
            y: contentTop + CGFloat(row) * rowHeight - scroll,
            width: size.width,
            height: size.height
        )
    }

    /// A column's left edge: evenly across the width, or on its own side of
    /// an active fold.
    private func columnX(_ column: Int, width: CGFloat) -> CGFloat {
        guard let folded = foldedColumns else {
            return Self.sideInset + leadingInset + CGFloat(column) * (width + Self.gutter)
        }
        let half = columns / 2
        if column < half {
            return folded.leadingX + CGFloat(column) * (width + Self.gutter)
        }
        return folded.trailingX + CGFloat(column - half) * (width + Self.gutter)
    }

    /// The card grown to the whole page: below the status bar, edge to edge.
    var pageFrame: CGRect {
        CGRect(x: 0, y: topInset, width: screen.width, height: pageHeight)
    }

    /// The scroll that puts this card's row in the middle of the space between
    /// the status bar (or the pinned Essentials bar under it) and the
    /// buttons, as far as the grid allows.
    func scroll(showing index: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        let card = frame(index: min(max(0, index), count - 1), scroll: 0)
        let visibleMiddle = (topInset + essentialsHeight + (screen.height - bottomClearance)) / 2
        return clamped(card.midY - visibleMiddle)
    }

    func clamped(_ scroll: CGFloat) -> CGFloat {
        min(maxScroll, max(0, scroll))
    }

    /// Past either end the grid follows the finger at a third of its pace.
    func rubberBanded(_ scroll: CGFloat) -> CGFloat {
        if scroll < 0 { return scroll / 3 }
        if scroll > maxScroll { return maxScroll + (scroll - maxScroll) / 3 }
        return scroll
    }

    /// The rows on screen, and a row either side, with the grid scrolled by
    /// `scroll`. It changes only as a row comes near or goes.
    func nearRows(scroll: CGFloat) -> ClosedRange<Int> {
        let low = Int(((scroll - rowHeight - contentTop) / rowHeight).rounded(.down))
        let high = Int(((scroll + screen.height + rowHeight - contentTop) / rowHeight).rounded(.down))
        let first = max(0, low)
        return first...max(first, high)
    }

    /// The same grid with another number of cards.
    func with(count: Int) -> PageGridGeometry {
        PageGridGeometry(
            screen: screen,
            count: count,
            topInset: topInset,
            bottomClearance: bottomClearance,
            essentialsHeight: essentialsHeight,
            fold: fold,
            leadingInset: leadingInset,
            trailingInset: trailingInset,
            fixedColumns: fixedColumns
        )
    }

    /// Whether a card is on screen, or a row away from it.
    func isNear(index: Int, scroll: CGFloat) -> Bool {
        let card = frame(index: index, scroll: scroll)
        return card.maxY > -rowHeight && card.minY < screen.height + rowHeight
    }
}

/// An iPhone held sideways. The tab overview lays out in three bands
/// instead of stacking: the Essentials as a column on the left, the cards in
/// the middle, and the buttons as a column on the right. The page's address
/// bar gets a little longer, not the whole width.
enum SidewaysLayout {
    /// The right column of buttons.
    static let controlsWidth: CGFloat = 92
    /// The address bar's widest, sideways.
    static let barMaxWidth: CGFloat = 440
    /// Cards across, between the two columns.
    static let columns = 3
    /// How far both columns reach past the usual margin, into the room
    /// beside the Dynamic Island (and the same on the other side), so the
    /// gap between the island and the column is half what it was.
    static let edgeReach: CGFloat = 12

    /// Wider than tall by a clear margin, on a phone: an open iPhone Duo is
    /// nearly square either way, and keeps its own layout.
    static func applies(to size: CGSize) -> Bool {
        PageGridGeometry.isPhone && size.width > size.height * 1.3
    }

    /// The Essentials column: one tile wide, the tile as wide as upright.
    static func essentialsWidth(screen: CGSize) -> CGFloat {
        EssentialsLayout.tileWidth(width: min(screen.width, screen.height)) + EssentialsLayout.padding * 2
    }

    /// The Essentials column's right edge, in the overview's coordinates.
    static func essentialsMaxX(screen: CGSize) -> CGFloat {
        PageGridGeometry.sideInset - edgeReach + essentialsWidth(screen: screen)
    }

    /// The height the Essentials column may take: the screen's, less the
    /// same margin above and below it.
    static func essentialsColumnHeight(screen: CGSize) -> CGFloat {
        screen.height - PageGridGeometry.topGap * 2
    }
}

extension PageGridGeometry {
    /// The overview's grid, upright or sideways. The browser and the
    /// overview both build it here, so a page always lands on its card.
    static func overview(
        screen: CGSize,
        count: Int,
        topInset: CGFloat,
        bottomClearance: CGFloat,
        essentialsShown: Bool,
        fold: GridFold?
    ) -> PageGridGeometry {
        guard SidewaysLayout.applies(to: screen) else {
            return PageGridGeometry(
                screen: screen,
                count: count,
                topInset: topInset,
                bottomClearance: bottomClearance,
                essentialsHeight: EssentialsLayout.height(shown: essentialsShown, topInset: topInset),
                fold: fold
            )
        }
        return PageGridGeometry(
            screen: screen,
            count: count,
            topInset: topInset,
            bottomClearance: bottomClearance,
            leadingInset: (essentialsShown ? SidewaysLayout.essentialsWidth(screen: screen) + gutter : 0)
                - SidewaysLayout.edgeReach,
            trailingInset: SidewaysLayout.controlsWidth + gutter - SidewaysLayout.edgeReach,
            fixedColumns: SidewaysLayout.columns
        )
    }
}

/// How far the grid is scrolled, shared by the overview and the browser.
///
/// An object rather than a value the browser holds: the grid scrolls up to
/// 120 times a second, and only the views that read the offset are redrawn,
/// which is the overview. The browser reads it only for the page's flights.
@MainActor
@Observable
final class GridScrollPosition {
    var offset: CGFloat = 0
    /// An iPhone Duo's vertical fold across the grid (iOS 27.1+), from the
    /// overview's own frame; nil without one. Shared like the scroll, so the
    /// page lands on its card where the grid really puts it.
    var fold: GridFold?
}

/// A vertical fold across the grid, in the grid's coordinates.
struct GridFold: Equatable, Sendable {
    var minX: CGFloat
    var maxX: CGFloat
    /// The fold is in use (the display is bent there), not just present.
    var isActive: Bool
}

/// Reads the iPhone Duo's fold from the system on iOS 27.1 and later. The
/// grid then keeps an even column count while a fold exists, and while it
/// is active, puts a column gap over it (Apple's guidance for card grids).
struct GridFoldReader: ViewModifier {
    let position: GridScrollPosition

    func body(content: Content) -> some View {
        #if LEGACY_SDK
        // Built with an older Xcode (the backup build): no fold to follow.
        content
        #else
        if #available(iOS 27.1, *) {
            content.onGeometryChange(for: GridFold?.self) { proxy in
                Self.fold(in: proxy)
            } action: { fold in
                if position.fold != fold { position.fold = fold }
            }
        } else {
            content
        }
        #endif
    }

    #if !LEGACY_SDK
    @available(iOS 27.1, *)
    private nonisolated static func fold(in proxy: GeometryProxy) -> GridFold? {
        // Inactive ones too, so the columns don't jump as the phone folds.
        let regions = proxy.reservedRegions(kind: .division, options: .includeInactive)
        // A fold across the width (a horizontal one) needs nothing from a
        // scrolling grid.
        guard let region = regions.first(where: { $0.frame.height > $0.frame.width }) else { return nil }
        let frame = region.frame
        guard frame.width > 0 else {
            // Inactive folds can report no size: the middle, then.
            let middle = proxy.size.width / 2
            return GridFold(minX: middle, maxX: middle, isActive: region.isActive)
        }
        return GridFold(minX: frame.minX, maxX: frame.maxX, isActive: region.isActive)
    }
    #endif
}

/// Moves the grid frame by frame once the finger lets go: it coasts and slows
/// like a system scroll view, and springs back past either end.
///
/// SwiftUI's own animation can't do this: it would show the grid at its end
/// position at once to every card that comes into view, so a card that only
/// fits on screen at the end would sit there while the others scroll past.
/// Here `scroll` is the true position every frame, so only the cards really
/// on screen are drawn, and they are drawn where they are.
///
/// The display link asks for up to 120 frames a second and iOS gives what the
/// screen runs at: 60 in Low Power Mode, or on a display without ProMotion.
@MainActor
final class GridScrollDriver: NSObject {
    /// How much speed is kept every millisecond, like UIScrollView's normal rate.
    private static let deceleration: Double = 0.998
    /// The spring back to an end, or to a given place: critically damped,
    /// settling in about half a second.
    private static let stiffness: Double = 180
    private static var damping: Double { 2 * stiffness.squareRoot() }

    private var link: CADisplayLink?
    private var lastTime: CFTimeInterval?
    private var velocity: Double = 0
    /// A fixed place to spring to; with none it coasts, then keeps in bounds.
    private var target: Double?
    /// A steady speed (points a second) until stopped or an end is reached:
    /// a card held at the grid's edge scrolls it.
    private var glideSpeed: Double?
    private var read: () -> CGFloat = { 0 }
    private var write: (CGFloat) -> Void = { _ in }
    private var bounds: () -> ClosedRange<CGFloat> = { 0...0 }

    var isRunning: Bool { link != nil }

    /// Coasts on from `velocity` (points a second, in the scroll's direction).
    func coast(
        velocity: CGFloat,
        read: @escaping () -> CGFloat,
        write: @escaping (CGFloat) -> Void,
        bounds: @escaping () -> ClosedRange<CGFloat>
    ) {
        self.velocity = Double(velocity)
        target = nil
        start(read: read, write: write, bounds: bounds)
    }

    /// Springs to `place`.
    func spring(
        to place: CGFloat,
        read: @escaping () -> CGFloat,
        write: @escaping (CGFloat) -> Void,
        bounds: @escaping () -> ClosedRange<CGFloat>
    ) {
        if !isRunning { velocity = 0 }
        target = Double(place)
        start(read: read, write: write, bounds: bounds)
    }

    /// Moves at a steady `speed` until stopped.
    func glide(
        speed: CGFloat,
        read: @escaping () -> CGFloat,
        write: @escaping (CGFloat) -> Void,
        bounds: @escaping () -> ClosedRange<CGFloat>
    ) {
        velocity = 0
        target = nil
        glideSpeed = Double(speed)
        start(read: read, write: write, bounds: bounds)
    }

    func stop() {
        link?.invalidate()
        link = nil
        lastTime = nil
        velocity = 0
        target = nil
        glideSpeed = nil
    }

    private func start(
        read: @escaping () -> CGFloat,
        write: @escaping (CGFloat) -> Void,
        bounds: @escaping () -> ClosedRange<CGFloat>
    ) {
        self.read = read
        self.write = write
        self.bounds = bounds
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        // The first frame has no time behind it: it only takes a reading.
        let dt = min(1.0 / 30, max(0, now - (lastTime ?? now)))
        lastTime = now
        guard dt > 0 else { return }

        var position = Double(read())
        let range = bounds()
        let low = Double(range.lowerBound)
        let high = Double(range.upperBound)

        if let glideSpeed {
            let next = min(high, max(low, position + glideSpeed * dt))
            write(CGFloat(next))
            if next == low || next == high { stop() }
            return
        }

        if target == nil, position >= low, position <= high {
            // Coasting inside the grid.
            velocity *= pow(Self.deceleration, dt * 1000)
            position += velocity * dt
            if abs(velocity) < 8 {
                write(CGFloat(position))
                stop()
                return
            }
        } else {
            // A spring: to the given place, or back to the end it went past.
            let goal = target.map { min(high, max(low, $0)) } ?? min(high, max(low, position))
            let force = -Self.stiffness * (position - goal) - Self.damping * velocity
            velocity += force * dt
            position += velocity * dt
            if abs(position - goal) < 0.4, abs(velocity) < 8 {
                write(CGFloat(goal))
                stop()
                return
            }
        }
        write(CGFloat(position))
    }
}

/// Every open page of the section on screen as a card, in a grid like
/// Safari's. The grid scrolls under the finger; a card opens with a tap,
/// closes with its × or a swipe sideways, and long press has the rest. It
/// sits between the page and the browser's buttons, which stay on screen and
/// change their controls, so the two never stack.
struct OpenPagesOverview: View {
    let pages: OpenPagesStore
    let spaces: [ZenSpace]
    /// How a pin from here is written; folders are offered only for pins.
    let saveKind: SaveKind
    /// The card the page itself stands in for right now.
    var hiddenCardID: String?
    /// The card growing back into its page, and how far it has got.
    var expandingCardID: String?
    var expansion: CGFloat
    /// A page that is not part of the grid yet.
    var excludedCardID: String?
    /// 0 with only the page on screen, 1 with the grid fully there.
    var reveal: CGFloat
    /// Status bar height: the page, and so each card, starts below it.
    var topInset: CGFloat
    /// Height of the browser's buttons, which stay over the overview.
    var bottomClearance: CGFloat
    /// How far the grid is scrolled. Shared with the browser, so the page
    /// lands on the card where the grid really shows it; see `GridScrollPosition`.
    let position: GridScrollPosition
    var onOpen: (OpenPage) -> Void
    /// A tile of the Essentials panel was tapped.
    var onOpenEssential: (BrowserEssential) -> Void = { _ in }

    /// The panel shows in the normal tabs, once there is an essential.
    private var essentialsShown: Bool {
        !pages.showsPrivate && !BrowserEssentials.shared.items.isEmpty
    }

    @Environment(\.colorScheme) private var scheme
    @State private var pinError: String?

    private var scroll: CGFloat {
        get { position.offset }
        nonmutating set { position.offset = newValue }
    }
    @State private var dragStartScroll: CGFloat?
    @State private var dragAxis: DragAxis?
    /// The card being swiped sideways to close it, and how far.
    @State private var swipedID: String?
    @State private var swipe: CGFloat = 0
    @State private var driver = GridScrollDriver()
    /// The card lifted to be moved elsewhere in the grid.
    @State private var draggingID: String?
    /// A page on its way to another device.
    @State private var sendTarget: SendTabTarget?

    private enum DragAxis { case vertical, sideways, ignored }

    private var visiblePages: [OpenPage] {
        pages.pages.filter { $0.id != excludedCardID }
    }

    var body: some View {
        GeometryReader { proxy in
            let grid = geometry(for: proxy.size)
            ZStack {
                backdrop
                    .ignoresSafeArea()

                if pages.pages.isEmpty {
                    emptyState
                        .padding(.bottom, bottomClearance)
                        .opacity(Double(reveal))
                } else {
                    cards(grid)
                }

                if essentialsShown {
                    // Pinned at the top, over the cards, which scroll under it.
                    // A card growing into its page passes over the bar's
                    // place: the bar fades out of its way.
                    let sideways = SidewaysLayout.applies(to: proxy.size)
                    let top = EssentialsLayout.top(topInset: topInset)
                    EssentialsPanel(
                        pages: pages,
                        width: proxy.size.width,
                        // Sideways a column on the left, centred top to
                        // bottom with the same margin above and below.
                        columnHeight: sideways ? SidewaysLayout.essentialsColumnHeight(screen: proxy.size) : nil,
                        tileWidth: EssentialsLayout.tileWidth(width: min(proxy.size.width, proxy.size.height)),
                        onOpen: onOpenEssential
                    )
                    .padding(.top, sideways ? 0 : top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: sideways ? .leading : .top)
                        .opacity(Double(reveal) * (expandingCardID == nil ? 1 : Double(max(0, 1 - expansion * 3))))
                        .allowsHitTesting(reveal > 0.99 && expandingCardID == nil)
                }
            }
            // A card let go of anywhere else stays where it was moved to.
            .onDrop(
                of: [.text],
                delegate: GridDropEnd(
                    draggingID: $draggingID,
                    onHover: { dragHover(atY: $0, in: grid) },
                    onEnd: { driver.stop() }
                )
            )
            .simultaneousGesture(gridGesture(grid))
            .onChange(of: proxy.size) { _, _ in
                // Opening or closing an iPhone Duo, or Split View, changes the
                // grid's height: the scroll stays inside it.
                let clamped = grid.clamped(scroll)
                if clamped != scroll { scroll = clamped }
            }
            .onChange(of: pages.pages.map(\.id)) { _, _ in
                // A page can go without passing through `close`: a popup
                // that closes itself, a page that expires. The grid must not
                // stay scrolled past its new end.
                let clamped = grid.clamped(scroll)
                if clamped != scroll, dragAxis != .vertical {
                    drive(grid) { $0.spring(to: clamped, read: $1, write: $2, bounds: $3) }
                }
            }
        }
        .onDisappear { driver.stop() }
        // The fold, read in the grid's own coordinates.
        .modifier(GridFoldReader(position: position))
        // The cards are laid out from the reader's origin, so the finger is
        // read from there too.
        .coordinateSpace(.named(Self.gridSpace))
        // Top to bottom like the page; see the page's own frame.
        .ignoresSafeArea(edges: .vertical)
        .sheet(item: $sendTarget) { SendToDeviceSheet(target: $0) }
        .alert(
            Text("browser.pin_failed"),
            isPresented: Binding(get: { pinError != nil }, set: { if !$0 { pinError = nil } })
        ) {
            Button("common.done", role: .cancel) {}
        } message: {
            Text(pinError ?? "")
        }
    }

    private func geometry(for size: CGSize) -> PageGridGeometry {
        .overview(
            screen: size,
            count: visiblePages.count,
            topInset: topInset,
            bottomClearance: bottomClearance,
            essentialsShown: essentialsShown,
            fold: position.fold
        )
    }

    // MARK: - Grid

    /// The cards are laid out once, unscrolled, and the whole grid slides by
    /// the scroll. While it scrolls only that slide changes from frame to
    /// frame: the cards themselves (with their menus, drag and drop) are
    /// built again only when a row comes near the screen or leaves it.
    private func cards(_ grid: PageGridGeometry) -> some View {
        let position = position
        return GridCards(
            pages: pages,
            cards: visiblePages,
            grid: grid,
            nearRows: grid.nearRows(scroll: scroll),
            activeID: pages.activeID,
            hiddenCardID: hiddenCardID,
            expandingCardID: expandingCardID,
            expansion: expansion,
            // A card grows to the screen, which the slide has moved.
            expansionScroll: expandingCardID == nil ? 0 : scroll,
            reveal: reveal,
            draggingID: draggingID,
            swipedID: swipedID,
            swipe: swipe,
            onOpen: { page in
                driver.stop()
                draggingID = nil
                onOpen(page)
            },
            onClose: { close($0) },
            onSend: { page in
                guard let url = page.url else { return }
                sendTarget = SendTabTarget(url: url, title: page.title)
            },
            onLift: { page in
                driver.stop()
                draggingID = page.id
                return NSItemProvider(object: page.id as NSString)
            },
            drop: { page, top in
                CardDrop(
                    targetID: page.id,
                    top: top,
                    draggingID: $draggingID,
                    pages: pages,
                    // From the unscrolled grid to the screen, as it is now.
                    onHover: { dragHover(atY: $0 - position.offset, in: grid) },
                    onEnd: { driver.stop() }
                )
            },
            menu: { menu(for: $0) }
        )
        .equatable()
        .offset(y: -scroll)
        .allowsHitTesting(reveal > 0.99)
    }

    private static let gridSpace = "OpenPagesOverview.grid"

    /// While a card is lifted: held near the top or the bottom of the grid,
    /// the grid scrolls that way, faster the closer it is to the edge. The
    /// finger is reported wherever it is, over a card or between cards.
    private func dragHover(atY y: CGFloat, in grid: PageGridGeometry) {
        guard draggingID != nil else { return }
        let zone: CGFloat = 110
        // Below the pinned Essentials bar, the grid's visible top.
        let top = topInset + grid.essentialsHeight + zone
        let bottom = grid.screen.height - bottomClearance - zone
        let depth: CGFloat
        if y < top {
            depth = -min(1, (top - y) / zone)
        } else if y > bottom {
            depth = min(1, (y - bottom) / zone)
        } else {
            depth = 0
        }
        guard depth != 0 else {
            if driver.isRunning { driver.stop() }
            return
        }
        let speed = (depth < 0 ? -1 : 1) * (250 + 1_050 * abs(depth))
        drive(grid) { $0.glide(speed: speed, read: $1, write: $2, bounds: $3) }
    }

    /// One finger, one decision: up and down scrolls the grid, sideways on a
    /// card swipes it away. Both follow the finger and hand its speed on.
    private func gridGesture(_ grid: PageGridGeometry) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(Self.gridSpace))
            .onChanged { value in
                if dragAxis == nil { chooseAxis(for: value, in: grid) }
                switch dragAxis {
                case .vertical:
                    guard draggingID == nil else { return }
                    let start = dragStartScroll ?? scroll
                    scroll = grid.rubberBanded(start - value.translation.height)
                case .sideways:
                    swipe = value.translation.width
                default:
                    break
                }
            }
            .onEnded { value in
                let axis = dragAxis
                dragAxis = nil
                dragStartScroll = nil
                switch axis {
                case .vertical:
                    if draggingID == nil { settle(value, in: grid) }
                case .sideways: releaseSwipe(value, in: grid)
                default: break
                }
            }
    }

    private func chooseAxis(for value: DragGesture.Value, in grid: PageGridGeometry) {
        // The Essentials bar pages its own rows: a drag that starts on it
        // leaves the grid where it is. It stays put while the grid scrolls.
        if essentialsShown {
            let top = EssentialsLayout.top(topInset: topInset)
            let onPanel = SidewaysLayout.applies(to: grid.screen)
                ? value.startLocation.x < SidewaysLayout.essentialsMaxX(screen: grid.screen)
                : (top...(top + EssentialsLayout.barHeight)).contains(value.startLocation.y)
            if onPanel {
                dragAxis = .ignored
                return
            }
        }
        // The finger catches the grid where it is.
        driver.stop()
        let width = abs(value.translation.width)
        let height = abs(value.translation.height)
        if height >= width {
            dragAxis = .vertical
            dragStartScroll = scroll
        } else if let id = cardID(at: value.startLocation, in: grid) {
            dragAxis = .sideways
            swipedID = id
            swipe = 0
        } else {
            dragAxis = .ignored
        }
    }

    /// The card under the finger.
    private func cardID(at point: CGPoint, in grid: PageGridGeometry) -> String? {
        let cards = visiblePages
        return cards.indices.first { grid.frame(index: $0, scroll: scroll).contains(point) }.map { cards[$0].id }
    }

    /// The grid coasts on at the finger's speed and comes to rest within its
    /// ends, springing back if it was pulled past one.
    private func settle(_ value: DragGesture.Value, in grid: PageGridGeometry) {
        // The finger moving up scrolls the grid down.
        let velocity = -value.velocity.height
        drive(grid) { $0.coast(velocity: velocity, read: $1, write: $2, bounds: $3) }
    }

    /// Hands the driver the scroll, and the grid's ends as they are on each
    /// frame: a card can close while the grid moves.
    private func drive(
        _ grid: PageGridGeometry,
        _ start: (
            GridScrollDriver,
            @escaping () -> CGFloat,
            @escaping (CGFloat) -> Void,
            @escaping () -> ClosedRange<CGFloat>
        ) -> Void
    ) {
        let position = position
        let pages = pages
        let excluded = excludedCardID
        start(
            driver,
            { position.offset },
            { position.offset = $0 },
            {
                // The same grid with today's count: sideways it keeps its
                // three columns, or the grid stopped short of its last row.
                let now = grid.with(count: pages.pages.filter { $0.id != excluded }.count)
                return 0...now.maxScroll
            }
        )
    }

    /// Thrown or pulled far enough the card leaves off the side and closes;
    /// otherwise it comes back.
    private func releaseSwipe(_ value: DragGesture.Value, in grid: PageGridGeometry) {
        guard let id = swipedID, let page = visiblePages.first(where: { $0.id == id }) else {
            swipedID = nil
            swipe = 0
            return
        }
        let thrown = abs(value.velocity.width) > 700 && (value.velocity.width < 0) == (swipe < 0)
        guard swipe != 0, thrown || abs(swipe) > grid.cardSize.width * 0.5 else {
            withAnimation(.spring(duration: 0.34, bounce: 0.2)) { swipe = 0 } completion: {
                if swipe == 0 { swipedID = nil }
            }
            return
        }
        AppServices.haptics.selectionChanged()
        let destination = (swipe < 0 ? -1 : 1) * grid.screen.width
        withAnimation(.easeOut(duration: 0.2)) { swipe = destination } completion: {
            close(page)
        }
    }

    // MARK: - Backdrop

    /// The app's own background, the one the overview always had. While a
    /// card grows into its page the page stays hidden behind it: only the
    /// status bar's strip, which is no part of a card, lets the page's own
    /// show through as the grid goes.
    private var backdrop: some View {
        // One background, the theme's glows included, faded in two parts.
        IrisBackground()
            .mask {
                VStack(spacing: 0) {
                    Color.black
                        .frame(height: topInset)
                        .opacity(Double(reveal))
                    Color.black
                        .opacity(expandingCardID == nil ? Double(reveal) : 1)
                }
            }
        // Nothing reaches the browser underneath.
        .contentShape(Rectangle())
        .onTapGesture {}
        .task(id: pages.activeID ?? pages.pages.first?.id) {
            if let page = pages.active ?? pages.pages.first { await pages.loadShot(of: page) }
        }
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("kept.empty_title")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.primary)
            Text("kept.empty_message")
                .font(.system(size: 15))
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
    }

    // MARK: - Menu

    /// Long press. Pin to space offers each space and, for a pin, its folders:
    /// the choice the browser's Pin offers.
    @ViewBuilder
    private func menu(for page: OpenPage) -> some View {
        if pages.keepsOnlyChosenPages, pages.canKeep(page) {
            Button {
                pages.toggleKeep(page.id)
            } label: {
                Label {
                    Text(page.isKept ? "browser.kept" : "browser.keep_page")
                } icon: {
                    Image(systemName: page.isKept ? "bookmark.fill" : "bookmark")
                }
            }
        }

        if let url = page.url {
            if !spaces.isEmpty, !page.model.isPrivate {
                Menu {
                    ForEach(spaces) { space in
                        let folders = saveKind == .pinned ? PinDestinationModel.folderEntries(in: space) : []
                        if folders.isEmpty {
                            Button(space.name) { pin(page, url: url, to: PinDestination(spaceId: space.id)) }
                        } else {
                            Menu(space.name) {
                                Button(space.name) { pin(page, url: url, to: PinDestination(spaceId: space.id)) }
                                ForEach(folders, id: \.folderId) { folder in
                                    Button(String(repeating: "   ", count: folder.depth) + folder.name) {
                                        pin(page, url: url, to: PinDestination(spaceId: space.id, folderId: folder.folderId))
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Label {
                        Text("kept.pin_to_space")
                    } icon: {
                        Image(systemName: "pin")
                    }
                }
            }

            Button {
                UIPasteboard.general.url = url
                AppServices.haptics.selectionChanged()
            } label: {
                Label {
                    Text("kept.copy_link")
                } icon: {
                    Image(systemName: "link")
                }
            }

            SwiftUI.ShareLink(item: url) {
                Label {
                    Text("browser.share")
                } icon: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }

        Divider()

        Button(role: .destructive) {
            close(page)
        } label: {
            Label {
                Text("kept.close_page")
            } icon: {
                Image(systemName: "xmark")
            }
        }
    }

    // MARK: - Actions

    /// The cards after it move up into the gap.
    private func close(_ page: OpenPage) {
        withAnimation(.spring(duration: 0.34, bounce: 0)) {
            _ = pages.close(page.id)
            if swipedID == page.id {
                swipedID = nil
                swipe = 0
            }
        }
    }

    /// Once the page belongs to a space it leaves the list; a failed write
    /// leaves it where it was.
    private func pin(_ page: OpenPage, url: URL, to destination: PinDestination) {
        let kind = saveKind
        Task { @MainActor in
            do {
                try await AppServices.pinWriter.addTab(
                    url: url,
                    title: page.title,
                    to: destination.spaceId,
                    // Normal tabs are never placed in a folder.
                    folderId: kind == .normal ? nil : destination.folderId,
                    kind: kind
                )
                AppServices.haptics.pinSucceeded()
                close(page)
            } catch {
                pinError = error.zenUserMessage
            }
        }
    }
}

/// The grid's cards, unscrolled; see `OpenPagesOverview.cards`.
///
/// Equal to the last one, SwiftUI skips building it again. The actions are
/// left out of that: they act on the same pages and state every time.
private struct GridCards<Menu: View>: View, Equatable {
    let pages: OpenPagesStore
    let cards: [OpenPage]
    let grid: PageGridGeometry
    let nearRows: ClosedRange<Int>
    let activeID: String?
    let hiddenCardID: String?
    let expandingCardID: String?
    let expansion: CGFloat
    let expansionScroll: CGFloat
    let reveal: CGFloat
    let draggingID: String?
    let swipedID: String?
    let swipe: CGFloat
    let onOpen: (OpenPage) -> Void
    let onClose: (OpenPage) -> Void
    let onSend: (OpenPage) -> Void
    let onLift: (OpenPage) -> NSItemProvider
    let drop: (OpenPage, CGFloat) -> CardDrop
    let menu: (OpenPage) -> Menu

    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated {
            a.pages === b.pages
                && a.cards.map(\.id) == b.cards.map(\.id)
                && a.grid == b.grid
                && a.nearRows == b.nearRows
                && a.activeID == b.activeID
                && a.hiddenCardID == b.hiddenCardID
                && a.expandingCardID == b.expandingCardID
                && a.expansion == b.expansion
                && a.expansionScroll == b.expansionScroll
                && a.reveal == b.reveal
                && a.draggingID == b.draggingID
                && a.swipedID == b.swipedID
                && a.swipe == b.swipe
        }
    }

    var body: some View {
        ZStack {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, page in
                let isExpanding = page.id == expandingCardID
                let isNear = nearRows.contains(index / grid.columns)
                // Only what is on screen, or a row away, is drawn at all: with
                // dozens of tabs the grid still draws a handful of cards.
                if isExpanding || isNear {
                    card(page, index: index, isExpanding: isExpanding, isNear: isNear)
                }
            }
        }
    }

    private func card(_ page: OpenPage, index: Int, isExpanding: Bool, isNear: Bool) -> some View {
        let grown = isExpanding ? expansion : 0
        let resting = grid.frame(index: index, scroll: 0)
        let target = grid.pageFrame.offsetBy(dx: 0, dy: expansionScroll)
        let frame = CGRect(
            x: resting.minX + (target.minX - resting.minX) * grown,
            y: resting.minY + (target.minY - resting.minY) * grown,
            width: resting.width + (target.width - resting.width) * grown,
            height: resting.height + (target.height - resting.height) * grown
        )
        let isCurrent = page.id == activeID
        // The others come in around the page as it shrinks.
        let settling = isCurrent || isExpanding ? 1 : 0.92 + 0.08 * reveal
        let isSwiped = page.id == swipedID
        return OpenPageCard(
            page: page,
            store: pages,
            isCurrent: isCurrent && expandingCardID == nil,
            hidesPicture: page.id == hiddenCardID,
            // Drawn at the card's width and scaled up, but as tall as the
            // growing frame's shape: a card shorter than the page lengthens
            // into the page's shape as it grows, rather than keeping the
            // card's and switching at the end.
            size: CGSize(
                width: grid.cardSize.width,
                height: grid.cardSize.width * frame.height / max(frame.width, 1)
            ),
            isNear: isNear,
            isExpanding: isExpanding,
            expansion: grown,
            isLifted: page.id == draggingID,
            onOpen: { onOpen(page) },
            onClose: { onClose(page) },
            onSend: page.url == nil || page.model.isPrivate ? nil : { onSend(page) },
            onLift: { onLift(page) },
            drop: drop(page, resting.minY)
        ) {
            menu(page)
        }
        .scaleEffect(frame.width / max(grid.cardSize.width, 1) * settling)
        .position(x: frame.midX + (isSwiped ? swipe : 0), y: frame.midY)
        .opacity(isCurrent || isExpanding ? 1 : Double(reveal))
        .opacity(isSwiped ? Double(1 - min(0.7, abs(swipe) / max(grid.cardSize.width * 1.6, 1))) : 1)
        .zIndex(isExpanding ? 1_000 : Double(index))
    }
}

/// A lifted card over another one: it takes that card's place in the order,
/// and the cards between slide over.
private struct CardDrop: DropDelegate {
    let targetID: String
    /// Where the card's top is in the grid, to tell the grid where the finger is.
    let top: CGFloat
    @Binding var draggingID: String?
    let pages: OpenPagesStore
    let onHover: (CGFloat) -> Void
    let onEnd: () -> Void

    func validateDrop(info: DropInfo) -> Bool { draggingID != nil }

    func dropEntered(info: DropInfo) {
        onHover(top + info.location.y)
        guard let moving = draggingID, moving != targetID else { return }
        AppServices.haptics.selectionChanged()
        withAnimation(.spring(duration: 0.32, bounce: 0)) {
            pages.move(moving, onto: targetID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        onHover(top + info.location.y)
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onEnd()
        draggingID = nil
        return true
    }
}

/// A lifted card between cards: it tells the grid where the finger is, and
/// let go there the order is already as it should be.
private struct GridDropEnd: DropDelegate {
    @Binding var draggingID: String?
    let onHover: (CGFloat) -> Void
    let onEnd: () -> Void

    func validateDrop(info: DropInfo) -> Bool { draggingID != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        onHover(info.location.y)
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onEnd()
        draggingID = nil
        return true
    }
}

/// `focus` jumps to where an animation ends, so a card can still be on screen
/// after it left the window: it lets go of its picture only after a moment.
private let pictureDropDelay: Duration = .milliseconds(600)

/// One page: the page in small, with a close button on it, a send button for
/// later, and its icon and title under it.
private struct OpenPageCard<Menu: View>: View {
    let page: OpenPage
    let store: OpenPagesStore
    /// The page the overview was opened from: outlined, like Safari's.
    let isCurrent: Bool
    let hidesPicture: Bool
    let size: CGSize
    /// On screen or a row away: it holds its picture.
    let isNear: Bool
    /// Growing to the whole screen: it casts nothing that could show through
    /// when it fades into the live page.
    let isExpanding: Bool
    /// 1 is grown to the whole page.
    let expansion: CGFloat
    /// Picked up to be moved: its place stays, faint.
    let isLifted: Bool
    var onOpen: () -> Void
    var onClose: () -> Void
    /// Send to another device; nil for a private page or one with no address.
    var onSend: (() -> Void)?
    var onLift: () -> NSItemProvider
    let drop: CardDrop
    @ViewBuilder var menu: () -> Menu

    @Environment(\.colorScheme) private var scheme

    private var radius: CGFloat { PageGridGeometry.cornerRadius }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    /// The controls on the card fade as it grows into its page.
    private var controlsOpacity: Double { Double(max(0, 1 - expansion * 3)) }

    var body: some View {
        OpenPageShot(page: page, store: store)
            .frame(width: size.width, height: size.height)
            .clipShape(CardOutline(radius: radius, expansion: expansion))
            .overlay {
                if isCurrent {
                    // The page on screen: the theme's accent (Classic's ink).
                    shape
                        .strokeBorder(
                            Palette.theme.isClassic ? Palette.ink(scheme).opacity(0.85) : Palette.accent(scheme),
                            lineWidth: 2.5
                        )
                        .allowsHitTesting(false)
                } else if !Palette.theme.isClassic && !isExpanding {
                    shape
                        .strokeBorder(Palette.tokens(scheme).rim, lineWidth: 0.75)
                        .allowsHitTesting(false)
                } else if scheme == .dark && !isExpanding {
                    // Dark: the shadow is lost on the background, so a faint
                    // light rim draws the card's edge.
                    shape
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
            // One picture, so the page's color under it never shows through
            // while the card fades.
            .compositingGroup()
            // None in dark mode, where it would not show on the background
            // and only cost each card a blur.
            .shadow(color: .black.opacity(isExpanding || scheme == .dark ? 0 : 0.18), radius: 8, y: 3)
            .opacity(hidesPicture ? 0 : 1)
            .contentShape(shape)
            .contentShape(.contextMenuPreview, shape)
            .contentShape(.dragPreview, shape)
            .onTapGesture(perform: onOpen)
            .contextMenu { menu() }
            // Held, then moved: like Safari, the menu gives way to the drag.
            .onDrag(onLift)
            .onDrop(of: [.text], delegate: drop)
            .opacity(isLifted ? 0.3 : 1)
            .overlay(alignment: .topTrailing) {
                closeButton
                    .opacity(hidesPicture ? 0 : controlsOpacity)
            }
            .overlay(alignment: .bottomLeading) {
                sendButton
                    .opacity(hidesPicture ? 0 : controlsOpacity)
            }
            .overlay(alignment: .bottom) {
                title
                    .offset(y: PageGridGeometry.titleHeight)
                    .opacity(hidesPicture ? 0 : controlsOpacity)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(isCurrent ? Text(verbatim: "\(page.title), \(String(localized: "kept.current_page"))") : Text(verbatim: page.title))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onOpen)
            .accessibilityAction(named: Text("kept.close_page")) { onClose() }
            .accessibilityHidden(hidesPicture)
            .task(id: isNear) {
                if isNear {
                    await store.loadShot(of: page)
                } else {
                    // Cancelled when the card comes back before the grid settles.
                    try? await Task.sleep(for: pictureDropDelay)
                    guard !Task.isCancelled else { return }
                    store.dropShot(of: page)
                }
            }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.black.opacity(0.55), in: Circle())
                // A bigger target than the circle it draws.
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(2)
        .accessibilityLabel(Text("kept.close_page"))
    }

    /// Send to another device on the Firefox account.
    @ViewBuilder
    private var sendButton: some View {
        if let onSend {
            Button(action: onSend) {
                Image(systemName: "laptopcomputer.and.arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 24)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    // A bigger target than the capsule it draws.
                    .padding(8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Send to device"))
        }
    }

    private var title: some View {
        HStack(spacing: 6) {
            icon
            Text(page.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: size.width - 8, alignment: .center)
        .frame(height: PageGridGeometry.titleHeight)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var icon: some View {
        if let url = page.url {
            Favicon(urlString: url.absoluteString, size: 15)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.secondary)
        }
    }
}

/// A card's outline. Grown back into its page, the card meets the status
/// bar's strip with a straight edge, so its top corners square off, but only
/// over the last stretch: until then it is a card like the others.
private struct CardOutline: Shape {
    let radius: CGFloat
    var expansion: CGFloat

    var animatableData: CGFloat {
        get { expansion }
        set { expansion = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let late = min(1, max(0, (expansion - 0.7) / 0.3))
        let top = radius * (1 - late * late * (3 - 2 * late))
        return UnevenRoundedRectangle(
            topLeadingRadius: top,
            bottomLeadingRadius: radius,
            bottomTrailingRadius: radius,
            topTrailingRadius: top,
            style: .continuous
        ).path(in: rect)
    }
}

/// The page as it looked when it was last on screen, on its own color; its
/// favicon until then. Only the page: the status bar's strip is not part of
/// a card. The card loads and lets go of the picture.
struct OpenPageShot: View {
    let page: OpenPage
    let store: OpenPagesStore

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            (page.model.themeColor ?? Palette.background(scheme))
            if let image = page.shot {
                Color.clear
                    .overlay(alignment: .top) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            } else if let url = page.url {
                Favicon(urlString: url.absoluteString, size: 36)
            }
        }
    }
}

/// The page count in a rounded square, the way Safari shows open tabs.
struct PageCountBadge: View {
    let count: Int
    var side: CGFloat = 22

    var body: some View {
        Text(verbatim: count > 99 ? "99+" : "\(count)")
            .font(.system(size: side > 22 ? 14 : 13, weight: .heavy, design: .rounded))
            .lineLimit(1)
            .padding(.horizontal, 4)
            .frame(minWidth: side, minHeight: side)
            .overlay(
                RoundedRectangle(cornerRadius: side * 0.32, style: .continuous)
                    .strokeBorder(lineWidth: 2)
            )
    }
}

/// A private page in the overview, and on its way there: no picture of the
/// site, only the private page's dark surface, its eyes and its name, in the
/// system's own white.
///
/// Laid out at a card's size and only scaled to the size it is shown at: the
/// flying page is the whole screen, and type set at that size takes other
/// letter widths than the card's, so the name would shift as the card takes over.
struct PrivatePageCover: View {
    /// A focused card's width on a phone, where the layout below is set.
    private static let cardWidth: CGFloat = 276

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Palette.background(.dark)
                VStack(spacing: 10) {
                    Image("incognito")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 35)
                    Text("browser.incognito")
                        .zenFont(17, weight: .semibold, design: .rounded)
                }
                .foregroundStyle(.secondary)
                .fixedSize()
                .scaleEffect(geometry.size.width / Self.cardWidth)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .environment(\.colorScheme, .dark)
    }
}
