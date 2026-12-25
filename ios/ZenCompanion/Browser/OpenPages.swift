import Foundation
import UIKit
import WebKit

/// What a page reports to the open pages it belongs to.
@MainActor
protocol MiniBrowserPageHost: AnyObject {
    /// `target=_blank` or `window.open`. Returns the web view of the new page,
    /// built on WebKit's [configuration].
    func openPopup(from model: MiniBrowserModel, url: URL?, configuration: WKWebViewConfiguration) -> WKWebView?
    func openInNewPage(_ url: URL, from model: MiniBrowserModel)
    /// `window.close()`.
    func pageRequestedClose(_ model: MiniBrowserModel)
    /// A popup turned out to be an ad: it closes, and its opener says so.
    func popupWasBlocked(_ model: MiniBrowserModel, url: URL)
    func pageDidChange(_ model: MiniBrowserModel)
    func pageDidFinishLoading(_ model: MiniBrowserModel)
    /// Returns true when the page was out of sight and simply went to sleep.
    func pageProcessDidTerminate(_ model: MiniBrowserModel) -> Bool
}

/// One page open on this phone. Pages stay open like in any browser, and on
/// disk, until they are closed; with "Keep only chosen pages" on, only those the
/// user keeps do. Neither kind ever enters Zen's data.
@MainActor
@Observable
final class OpenPage: Identifiable {
    let id: String
    let model: MiniBrowserModel
    /// Opened from one of a space's own tabs: it stays only once the user
    /// browses away, so the list does not fill with copies of pinned tabs.
    let openedFromSpace: Bool
    /// The page a link opened this one from. Back returns there once this
    /// page's own history runs out.
    var openerID: String?
    /// When the page was saved to stay; nil until then.
    var keptAt: Date?
    /// The browser Essential this page is the open copy of. Such a page is
    /// not a tab: it stays out of the grid and the count, and is never saved,
    /// so it starts at the essential's address after the app quits.
    var essentialID: UUID?
    var lastUsedAt: Date
    /// The page as it last looked, for the list and the address bar swipe.
    var shot: UIImage?
    /// Bumped when `shot` is let go, so a load still under way does not bring it back.
    @ObservationIgnored var shotGeneration = 0
    /// True when `shot` is the picture on disk, so letting go of it loses nothing.
    @ObservationIgnored var shotStored = false
    /// The user stopped keeping this page, so it goes with the browser.
    @ObservationIgnored var released = false
    /// WebKit's history blob while the page has no web view.
    @ObservationIgnored var history: Any?

    var isKept: Bool { keptAt != nil }
    var url: URL? { model.pageURL }
    var title: String {
        guard let url else { return String(localized: "kept.new_page") }
        return PageTitle.headline(model.pageTitle, url: url)
    }

    init(
        id: String = UUID().uuidString,
        model: MiniBrowserModel,
        openedFromSpace: Bool = false,
        openerID: String? = nil,
        keptAt: Date? = nil,
        lastUsedAt: Date
    ) {
        self.id = id
        self.model = model
        self.openedFromSpace = openedFromSpace
        self.openerID = openerID
        self.keptAt = keptAt
        self.lastUsedAt = lastUsedAt
    }
}

/// How long a page stays once the user has left it. Forever by default: the
/// browser is the app's main screen, so tabs behave like any browser's.
enum KeptPageLifetime: String, CaseIterable, Identifiable {
    case never
    case day
    case week
    case month

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return String(localized: "settings.kept_lifetime.never")
        case .day: return String(localized: "settings.kept_lifetime.day")
        case .week: return String(localized: "settings.kept_lifetime.week")
        case .month: return String(localized: "settings.kept_lifetime.month")
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .never: return nil
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        }
    }

    @MainActor
    static func stored(in preferences: PreferencesStoring) -> KeptPageLifetime {
        preferences.string(PreferenceKeys.keptPageLifetime, scope: .standard)
            .flatMap(KeptPageLifetime.init(rawValue:)) ?? .never
    }
}

/// What ending a browser session does with a page.
enum LeaveAction: Equatable {
    case update
    case keep
    case discard
}

enum KeptPagesPolicy {
    /// A kept page stays and takes its latest address. Any other page stays too,
    /// unless "Keep only chosen pages" is on. Even then a page is not kept
    /// when there is nothing worth reopening (no web address, a failed load),
    /// when it was just pinned into a space, when the user stopped keeping it
    /// during this visit, or when it is a space's tab that was opened and left
    /// without browsing away from it.
    static func onLeave(
        isKept: Bool,
        keepEveryPage: Bool,
        url: URL?,
        failed: Bool,
        pinnedHere: Bool,
        releasedHere: Bool,
        openedFromSpace: Bool,
        browsedAway: Bool
    ) -> LeaveAction {
        if isKept { return .update }
        guard keepEveryPage else { return .discard }
        guard let scheme = url?.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return .discard }
        if failed || pinnedHere || releasedHere { return .discard }
        if openedFromSpace && !browsedAway { return .discard }
        return .keep
    }
}

/// Every page open on this phone, the one on screen and what stays on disk.
///
/// The pages live here and not in the browser view, so they outlast it, the way
/// tabs outlast a browser window. Pages that were never saved to stay go when
/// the browser closes, and the setting decides which ones those are. Only the most
/// recently used pages hold a web view; the others sleep with their history and
/// wake when they are shown. Kept pages live in Application Support as one JSON
/// file plus a picture and a history file per page. They belong to the phone
/// and not to the account, so signing out keeps them.
@MainActor
@Observable
final class OpenPagesStore: MiniBrowserPageHost {
    static let shared: OpenPagesStore = {
        let store = OpenPagesStore(
            directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("OpenPages", isDirectory: true)
        )
        store.observeSystem()
        return store
    }()

    /// Pages with a live web view, the one on screen included. A live page
    /// comes back instantly with its scripts still running; each one costs a
    /// web content process.
    static let liveLimit = 4

    /// Every page, normal and private. Oldest first; new pages join at the
    /// end, or right after their opener.
    private(set) var allPages: [OpenPage] = []
    /// The page on screen; nil while the browser is closed.
    private(set) var activeID: String?
    /// The section the reader is in: private tabs, or normal tabs. The
    /// overview, the tab count and the address bar swipe show only its pages.
    private(set) var showsPrivate = false

    /// The pages of the section on screen.
    var pages: [OpenPage] {
        allPages.filter { $0.model.isPrivate == showsPrivate && $0.essentialID == nil }
    }

    var normalPageCount: Int { allPages.filter { !$0.model.isPrivate && $0.essentialID == nil }.count }

    // MARK: - Essentials

    /// The open page of an essential, if it has one.
    func essentialPage(_ id: UUID) -> OpenPage? {
        allPages.first { $0.essentialID == id }
    }

    /// Puts an essential on screen: its page if it is open, otherwise a new
    /// one at the saved address.
    @discardableResult
    func openEssential(_ item: BrowserEssential) -> OpenPage {
        if let page = essentialPage(item.id) {
            activate(page.id)
            return page
        }
        let model = makeModel(item.url)
        model.restore(title: item.title)
        let stamp = now()
        let page = OpenPage(model: model, keptAt: stamp, lastUsedAt: stamp)
        page.essentialID = item.id
        return insert(page, after: nil)
    }

    /// ⟳: the essential's page goes, so the next tap starts at its address.
    func resetEssential(_ id: UUID) {
        guard let page = essentialPage(id) else { return }
        close(page.id)
    }

    /// Whether this page is an essential's.
    func isEssential(_ model: MiniBrowserModel) -> Bool {
        allPages.first { $0.model === model }?.essentialID != nil
    }

    /// The menu's Pin: the tab becomes an essential (it leaves the grid for
    /// the panel), or an essential's page goes back to being a tab. False
    /// when nothing changed (the list is full, or the page can't be one).
    @discardableResult
    func toggleEssential(for model: MiniBrowserModel) -> Bool {
        guard !model.isPrivate, let page = allPages.first(where: { $0.model === model }) else { return false }
        let essentials = BrowserEssentials.shared
        if let id = page.essentialID {
            essentials.remove(id)
            page.essentialID = nil
            if page.keptAt == nil { page.keptAt = now() }
        } else {
            guard let url = page.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let item = essentials.add(url: url, title: model.pageTitle) else { return false }
            // Already an essential with a page of its own: that one goes, and
            // this tab takes its place.
            if let other = essentialPage(item.id), other.id != page.id {
                close(other.id)
            }
            page.essentialID = item.id
        }
        persist()
        return true
    }

    /// Whether this account can write normal tabs. Follows the synced browser.
    @ObservationIgnored var allowsNormalTabs = false {
        didSet { allPages.forEach { $0.model.allowsNormalTabs = allowsNormalTabs } }
    }

    /// Whether saving into a space is offered. Follows the signed-in state:
    /// signed out, every page's pin control is off.
    @ObservationIgnored var canSave = true {
        didSet { allPages.forEach { $0.model.canSave = canSave } }
    }

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let preferences: PreferencesStoring
    @ObservationIgnored private let now: () -> Date
    /// Page ids in the order the address bar swipes through, while switching.
    private var switchingOrder: [String]?
    @ObservationIgnored private var switchingRelease: Task<Void, Never>?
    @ObservationIgnored private let makeModel: @MainActor (URL?) -> MiniBrowserModel
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(
        directory: URL,
        preferences: PreferencesStoring = AppServices.preferences,
        now: @escaping () -> Date = Date.init,
        makeModel: @escaping @MainActor (URL?) -> MiniBrowserModel = { MiniBrowserModel(initialURL: $0) }
    ) {
        self.directory = directory
        self.preferences = preferences
        self.now = now
        self.makeModel = makeModel
        allPages = Self.read(from: directory).compactMap { saved in
            let isPrivate = saved.isPrivate == true || saved.privateDataID != nil
            // Private tabs come back only with "Keep private tabs" on.
            if isPrivate, !UserDefaults.standard.bool(forKey: "privateTabs.keep") { return nil }
            let model = makeModel(saved.url)
            model.restore(title: saved.title)
            // A kept private tab starts over with empty website data.
            if isPrivate { model.makePrivate(UUID()) }
            model.markAddressAsVisited()
            let page = OpenPage(id: saved.id, model: model, keptAt: saved.keptAt, lastUsedAt: saved.lastUsedAt)
            model.host = self
            return page
        }
        closeExpired()
        // On-disk private data from earlier builds goes.
        PrivateBrowsing.startUp()
    }

    // MARK: - Reading

    var active: OpenPage? {
        guard let activeID else { return nil }
        return page(activeID)
    }

    func page(_ id: String) -> OpenPage? {
        allPages.first { $0.id == id }
    }

    // MARK: - Sections

    /// Goes to the private or the normal section. The page on screen leaves;
    /// the overview shows the other section's pages. Going back to normal
    /// tabs closes the private ones, unless "Keep private tabs" is on.
    func showSection(private: Bool) {
        guard showsPrivate != `private` else { return }
        if let current = active { leaveScreen(current) }
        activeID = nil
        releaseSwitchingOrder()
        showsPrivate = `private`
        if !`private`, !PrivateTabsSettings.shared.keepTabs {
            closePrivatePages()
        }
        persist()
    }

    /// Closes every private tab, kept ones too, and goes back to normal
    /// tabs: for a forgotten Z-Browser code, which erases what it locked.
    func closeAllPrivatePages() {
        if showsPrivate {
            if let current = active { leaveScreen(current) }
            activeID = nil
            releaseSwitchingOrder()
            showsPrivate = false
        }
        closePrivatePages()
        persist()
    }

    /// Every private page goes, with all of its website data.
    private func closePrivatePages() {
        let gone = allPages.filter(\.model.isPrivate)
        guard !gone.isEmpty else { return }
        for page in gone {
            page.model.sleep()
            removeFiles(of: page)
            WebExtensions.pageClosed(page)
        }
        allPages.removeAll { $0.model.isPrivate }
        discardPrivateData(of: gone)
    }

    /// Least recently used first, the page on screen last: the order of the
    /// deck, where further right is more recent, as with the running apps.
    var recencyOrder: [OpenPage] {
        pages.filter { $0.id != activeID }.sorted { $0.lastUsedAt < $1.lastUsedAt }
            + pages.filter { $0.id == activeID }
    }

    /// The order the deck and the address bar share. It holds still while the
    /// user is switching, so swiping back lands on the page just left and a
    /// page swiped to does not jump to the front of the deck yet.
    ///
    /// Safari's order: the tabs as they were opened (a link's tab right after
    /// its opener), the same in the grid and in the swipe, so nothing reorders
    /// while the reader switches.
    var deckOrder: [OpenPage] {
        pages
    }

    /// The pages either side of the active one, for the address bar swipe:
    /// the same neighbours the deck shows it between.
    var neighbours: (previous: OpenPage?, next: OpenPage?) {
        let ordered = deckOrder
        guard let activeID, let index = ordered.firstIndex(where: { $0.id == activeID }) else { return (nil, nil) }
        return (
            index > 0 ? ordered[index - 1] : nil,
            index < ordered.count - 1 ? ordered[index + 1] : nil
        )
    }

    /// A swipe started: the order stays as it is until the user settles.
    func beginSwitching() {
        switchingRelease?.cancel()
        if switchingOrder == nil { switchingOrder = recencyOrder.map(\.id) }
    }

    /// A swipe ended. A page stayed on for a moment becomes the most recent
    /// one, the way a running app moves to the front once it has been used.
    func finishSwitching(after delay: Duration = .seconds(3)) {
        switchingRelease?.cancel()
        switchingRelease = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.switchingOrder = nil
        }
    }

    /// A page was chosen in the deck: it is the current one at once.
    func releaseSwitchingOrder() {
        switchingRelease?.cancel()
        switchingOrder = nil
    }

    /// Keeping a page is a choice only with "Keep only chosen pages" on; the
    /// Keep controls exist for that mode alone.
    var keepsOnlyChosenPages: Bool {
        preferences.bool(PreferenceKeys.keepOnlyChosenPages, scope: .standard)
    }

    func canKeep(_ page: OpenPage) -> Bool {
        if page.isKept { return true }
        guard page.model.pageError == nil else { return false }
        return Self.isWebAddress(page.url)
    }

    // MARK: - Opening and switching

    /// Opens a new page and puts it on screen.
    /// A new page in the private section is private, with data of its own.
    @discardableResult
    func open(url: URL?, title: String? = nil, openedFromSpace: Bool = false) -> OpenPage {
        let model = makeModel(url)
        if let title { model.restore(title: title) }
        if showsPrivate { model.makePrivate(UUID()) }
        return insert(OpenPage(model: model, openedFromSpace: openedFromSpace, lastUsedAt: now()), after: nil)
    }

    private func insert(_ page: OpenPage, after opener: OpenPage?) -> OpenPage {
        page.model.host = self
        page.model.allowsNormalTabs = allowsNormalTabs
        page.model.canSave = canSave
        if let opener, let index = allPages.firstIndex(where: { $0.id == opener.id }) {
            allPages.insert(page, at: index + 1)
        } else {
            allPages.append(page)
        }
        WebExtensions.pageOpened(page)
        activate(page.id)
        return page
    }

    /// Puts a page on screen and leaves the one that was there. The reader
    /// is in the page's section from then on.
    func activate(_ id: String) {
        guard let page = page(id) else { return }
        let previous = active
        if let current = previous, current.id != id {
            leaveScreen(current)
        }
        showsPrivate = page.model.isPrivate
        page.lastUsedAt = now()
        activeID = id
        wake(page)
        trimLivePages()
        persist()
        if previous?.id != id { WebExtensions.pageActivated(page, previous: previous) }
    }

    private func leaveScreen(_ page: OpenPage) {
        page.model.didLeaveScreen()
        page.lastUsedAt = now()
        saveHistory(of: page)
    }

    private func wake(_ page: OpenPage) {
        guard page.model.webView == nil else { return }
        page.model.wake(history: page.history ?? storedHistory(of: page))
        page.history = nil
    }

    /// Wakes the pages either side of the active one, so they can follow the
    /// finger as real pages rather than as pictures.
    func prepareNeighbours() {
        let around = neighbours
        for page in [around.previous, around.next].compactMap({ $0 }) {
            // The swipe shows this picture until the woken page paints.
            Task { await loadShot(of: page) }
            wake(page)
        }
    }

    private func putToSleep(_ page: OpenPage) {
        if let history = page.model.sleep() {
            page.history = history
            writeHistory(history, of: page)
        }
    }

    /// Keeps the most recently used pages live. `keepingPrivate` leaves
    /// private pages alone: asleep, a private page loses its sign-ins.
    private func trimLivePages(limit: Int = OpenPagesStore.liveLimit, keepingPrivate: Bool = false) {
        let live = allPages
            .filter { $0.model.webView != nil && $0.id != activeID }
            .filter { !(keepingPrivate && $0.model.isPrivate) }
            .sorted { $0.lastUsedAt > $1.lastUsedAt }
        for page in live.dropFirst(max(0, limit - 1)) {
            putToSleep(page)
        }
    }

    /// Puts a page where another one is. The swipe follows the same order.
    func move(_ id: String, onto target: String) {
        guard id != target,
              let from = allPages.firstIndex(where: { $0.id == id }),
              let to = allPages.firstIndex(where: { $0.id == target }) else { return }
        allPages.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        persist()
    }

    // MARK: - Closing

    /// Ends a page. Back on screen comes the page that opened it, otherwise
    /// the one used last. Returns false when no page is left on screen.
    @discardableResult
    func close(_ id: String) -> Bool {
        guard let index = allPages.firstIndex(where: { $0.id == id }) else { return activeID != nil }
        let page = allPages[index]
        let wasActive = activeID == id
        page.model.sleep()
        allPages.remove(at: index)
        WebExtensions.pageClosed(page)
        removeFiles(of: page)
        discardPrivateData(of: [page])
        for other in allPages where other.openerID == id {
            other.openerID = page.openerID
        }
        if wasActive {
            activeID = nil
            // The deck runs by recency: the page used last in this section
            // comes back.
            let next = page.openerID.flatMap(self.page) ?? pages.max { $0.lastUsedAt < $1.lastUsedAt }
            if let next {
                activate(next.id)
            }
        }
        persist()
        return activeID != nil
    }

    /// Ends every page of the section on screen.
    func closeAll() {
        let gone = pages
        for page in gone {
            page.model.sleep()
            removeFiles(of: page)
            WebExtensions.pageClosed(page)
        }
        let goneIDs = Set(gone.map(\.id))
        allPages.removeAll { goneIDs.contains($0.id) }
        activeID = nil
        discardPrivateData(of: gone)
        persist()
    }

    /// Pages that stay let go of their web views; the others go.
    func endBrowserSession() {
        let onScreen = activeID
        activeID = nil
        for page in allPages {
            page.model.didLeaveScreen()
            // Only what was in use: the others keep counting down.
            if page.id == onScreen { page.lastUsedAt = now() }
            saveIfItStays(page)
            guard page.isKept else {
                page.model.sleep()
                removeFiles(of: page)
                continue
            }
            putToSleep(page)
        }
        let gone = allPages.filter { !$0.isKept }
        allPages.removeAll { !$0.isKept }
        discardPrivateData(of: gone)
        // A page's way back ends with the page it led to.
        for page in allPages where page.openerID.flatMap(self.page) == nil {
            page.openerID = nil
        }
        persist()
    }

    /// The browser stepped aside for the sidebar. Unlike `endBrowserSession`,
    /// every page stays open with its web view, and the one on screen stays
    /// the active page, so coming back is instant. What would stay is saved
    /// now, as on going to the background.
    func suspend() {
        if let active {
            active.model.didLeaveScreen()
            active.lastUsedAt = now()
        }
        for page in allPages {
            saveIfItStays(page)
            saveHistory(of: page)
        }
        persist()
    }

    /// Puts the browser back on screen: the page used last, or a new blank
    /// page when none is open.
    func resumeOrOpenBlank() {
        if let id = activeID ?? recencyOrder.last?.id {
            activate(id)
        } else {
            open(url: nil)
        }
    }

    /// Pages past the chosen lifetime close by themselves. The page on
    /// screen is in use, so it is never one of them.
    func closeExpired() {
        guard let interval = KeptPageLifetime.stored(in: preferences).interval else { return }
        let deadline = now().addingTimeInterval(-interval)
        for page in allPages where page.isKept && page.id != activeID && page.lastUsedAt <= deadline {
            close(page.id)
        }
    }

    // MARK: - Keeping

    /// Keep Page / Kept. Tapping again lets the page go with the browser.
    func toggleKeep(_ id: String) {
        guard let page = page(id) else { return }
        if page.isKept {
            release(page)
            AppServices.haptics.selectionChanged()
        } else if canKeep(page) {
            keep(page)
            AppServices.haptics.pinSucceeded()
        }
    }

    private func keep(_ page: OpenPage) {
        guard !page.isKept else { return }
        page.keptAt = now()
        page.released = false
        if let shot = page.shot { writeShot(shot, of: page) }
        saveHistory(of: page)
        persist()
    }

    private func release(_ page: OpenPage, byUser: Bool = true) {
        page.keptAt = nil
        if byUser { page.released = true }
        restoreShot(of: page)
        removeFiles(of: page)
        persist()
    }

    private var privateDataIDs: Set<UUID> {
        Set(allPages.compactMap(\.model.privateDataID))
    }

    /// Private pages that went take their website data with them, unless a
    /// popup of theirs still has it open.
    private func discardPrivateData(of gone: [OpenPage]) {
        // Every way a page closes comes through here.
        HistoryAutoDelete.clean(keepingOpen: allPages.map(\.url))
        let inUse = privateDataIDs
        for id in Set(gone.compactMap(\.model.privateDataID)) where !inUse.contains(id) {
            PrivateBrowsing.discard(id)
        }
    }

    private func saveIfItStays(_ page: OpenPage) {
        let model = page.model
        let action = KeptPagesPolicy.onLeave(
            isKept: page.isKept,
            keepEveryPage: !keepsOnlyChosenPages,
            url: page.url,
            failed: model.pageError != nil,
            pinnedHere: false,
            releasedHere: page.released,
            openedFromSpace: page.openedFromSpace,
            browsedAway: model.webView?.canGoBack ?? model.sleptWithBackHistory
        )
        if action == .keep { keep(page) }
    }

    // MARK: - Page reports

    func openPopup(from model: MiniBrowserModel, url: URL?, configuration: WKWebViewConfiguration) -> WKWebView? {
        let opener = allPages.first { $0.model === model }
        let popup = makeModel(url ?? URL(string: "about:blank"))
        popup.inheritPrivacy(from: model, sharingData: true)
        let webView = MiniBrowserWebDriver.attach(to: popup, configuration: configuration)
        // Watched until its first page shows: a popup opened blank and sent
        // to an ad afterwards is still caught.
        popup.popupOpenerHost = model.webView?.url?.host ?? model.pageURL?.host ?? ""
        popup.isPageWindow = true
        let page = OpenPage(model: popup, openerID: opener?.id, lastUsedAt: now())
        _ = insert(page, after: opener)
        return webView
    }

    func openInNewPage(_ url: URL, from model: MiniBrowserModel) {
        let opener = allPages.first { $0.model === model }
        let newModel = makeModel(url)
        newModel.inheritPrivacy(from: model, sharingData: false)
        let page = OpenPage(model: newModel, openerID: opener?.id, lastUsedAt: now())
        _ = insert(page, after: opener)
    }

    func pageRequestedClose(_ model: MiniBrowserModel) {
        guard let page = allPages.first(where: { $0.model === model }) else { return }
        close(page.id)
    }

    func popupWasBlocked(_ model: MiniBrowserModel, url: URL) {
        guard let page = allPages.first(where: { $0.model === model }) else { return }
        let opener = page.openerID.flatMap(self.page)
        close(page.id)
        if let opener {
            activate(opener.id)
            opener.model.showBlockedNavigation(to: url, popup: true)
        }
    }

    func pageDidChange(_ model: MiniBrowserModel) {
        if let page = allPages.first(where: { $0.model === model }) { WebExtensions.pageChanged(page) }
        guard allPages.contains(where: { $0.model === model && $0.isKept }) else { return }
        persist()
    }

    /// A page that stays is saved as soon as it has loaded, not only when the
    /// browser closes: the app can end at any moment without saying so.
    func pageDidFinishLoading(_ model: MiniBrowserModel) {
        guard let page = allPages.first(where: { $0.model === model }) else { return }
        WebExtensions.pageChanged(page)
        saveIfItStays(page)
        saveHistory(of: page)
        guard page.id == activeID else { return }
        Task { await capture(page) }
    }

    func pageProcessDidTerminate(_ model: MiniBrowserModel) -> Bool {
        guard let page = allPages.first(where: { $0.model === model }) else { return false }
        guard page.id != activeID else {
            // The page in front ran out of memory: the others let theirs go,
            // so its reload has room.
            trimLivePages(limit: 1)
            return false
        }
        putToSleep(page)
        return true
    }

    // MARK: - Pictures

    /// Pictures the page as it looks now. Only the web view is drawn, so the
    /// bar and menus never end up in it, and it has to be on screen. The page
    /// keeps a small copy; the full picture comes back for the zoom into the
    /// overview and is not held on to.
    @discardableResult
    func capture(_ page: OpenPage) async -> UIImage? {
        guard let webView = page.model.webView, webView.window != nil,
              webView.bounds.width > 0, webView.bounds.height > 0 else { return nil }
        guard let image = try? await webView.takeSnapshot(configuration: WKSnapshotConfiguration()) else { return nil }
        // Shrunk away from the main thread: the snapshot is taken as the page
        // starts flying to its card, and drawing it small there would cost
        // that flight frames.
        let small = await Task.detached(priority: .userInitiated) { Self.shrunk(image) }.value
        page.shot = small
        page.shotStored = false
        // The page may have been closed while the snapshot was on its way.
        if page.isKept, self.page(page.id) != nil { writeShot(small, of: page) }
        return image
    }

    private nonisolated static func shrunk(_ image: UIImage) -> UIImage {
        guard image.size.width > shotWidth else { return image.preparingForDisplay() ?? image }
        let size = CGSize(width: shotWidth, height: image.size.height * shotWidth / image.size.width)
        // The scale is set here: the default asks the screen, a main-thread call.
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    func loadShot(of page: OpenPage) async {
        guard page.shot == nil else { return }
        let file = fileURL(page.id, "jpg")
        let generation = page.shotGeneration
        // Read and unpacked here: a JPEG is otherwise unpacked on the main
        // thread the first time it is drawn, a hitch for each row of cards
        // that scrolls into view.
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: file), let image = UIImage(data: data) else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
        // Let go again while it loaded: the card is no longer near the focus.
        guard page.shotGeneration == generation else { return }
        if page.shot == nil, let image {
            page.shot = image
            // What the disk holds, so letting go of it costs nothing.
            page.shotStored = true
        }
    }

    /// Reads a kept page's picture back from its file. Letting go of the page
    /// deletes that file, and a card far from the deck's focus has already
    /// dropped the picture, so it must be here before that happens.
    private func restoreShot(of page: OpenPage) {
        guard page.shot == nil else { return }
        guard let data = try? Data(contentsOf: fileURL(page.id, "jpg")), let image = UIImage(data: data) else { return }
        page.shot = image
        // The file goes right after this.
        page.shotStored = false
    }

    /// A card far from the deck's focus lets go of its picture, but only when
    /// the disk can give it back: the page is kept and the picture it holds is
    /// the one on disk (writes are synchronous here, so a write that failed
    /// left an older file behind). The page on screen and pages with a web view
    /// keep theirs.
    func dropShot(of page: OpenPage) {
        guard page.id != activeID, page.model.webView == nil, page.isKept else { return }
        if page.shot != nil {
            guard page.shotStored, FileManager.default.fileExists(atPath: fileURL(page.id, "jpg").path) else { return }
        }
        page.shotGeneration += 1
        page.shot = nil
        page.shotStored = false
    }

    private nonisolated static let shotWidth = 240.0

    /// A private page's picture stays in memory only.
    private func writeShot(_ image: UIImage, of page: OpenPage) {
        guard !page.model.isPrivate, let data = image.jpegData(compressionQuality: 0.72) else { return }
        ensureDirectory()
        // On the main actor, like the removal: a write still under way could
        // otherwise bring back the file of a page that just went. A failed
        // write leaves the older file, so the page keeps the newer picture.
        page.shotStored = (try? data.write(to: fileURL(page.id, "jpg"), options: .atomic)) != nil
    }

    // MARK: - History

    private func saveHistory(of page: OpenPage) {
        // A sleeping page holds what its web view gave up.
        guard let history = page.model.webView?.interactionState ?? page.history else { return }
        page.history = history
        writeHistory(history, of: page)
    }

    /// A private page's history never goes to disk.
    private func writeHistory(_ history: Any, of page: OpenPage) {
        guard page.isKept, !page.model.isPrivate, let data = history as? Data else { return }
        ensureDirectory()
        try? data.write(to: fileURL(page.id, "state"), options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func storedHistory(of page: OpenPage) -> Any? {
        guard page.isKept, !page.model.isPrivate else { return nil }
        return try? Data(contentsOf: fileURL(page.id, "state"))
    }

    // MARK: - System

    private func observeSystem() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnterBackground() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { BackgroundKeepAlive.shared.stop() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.trimLivePages(limit: 1) }
        })
        observers.append(center.addObserver(
            forName: BrowserVPN.routeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Once connected (or off): pages already open take the new
                // WebRTC block and time zone.
                guard BrowserVPN.shared.isRouteSettled, let self else { return }
                for page in self.allPages { page.model.vpnRouteChanged() }
            }
        })
    }

    /// The app may not come back, so what would stay on close is saved now.
    private func didEnterBackground() {
        // The open page stays as it was for a while, instead of iOS
        // freezing it and ending it for memory.
        if activeID != nil { BackgroundKeepAlive.shared.start() }
        // Out of sight, the app keeps the page on screen and the one used
        // before it live, and lets the others sleep: less memory in the
        // background, so iOS is less likely to end the app, and the tabs
        // come back faster when it does not.
        trimLivePages(limit: 2, keepingPrivate: true)
        for page in allPages {
            saveIfItStays(page)
            if page.id == activeID { page.lastUsedAt = now() }
            saveHistory(of: page)
        }
        persist()
    }

    // MARK: - Files

    private func fileURL(_ id: String, _ suffix: String) -> URL {
        directory.appendingPathComponent("\(id).\(suffix)")
    }

    private func removeFiles(of page: OpenPage) {
        try? FileManager.default.removeItem(at: fileURL(page.id, "jpg"))
        try? FileManager.default.removeItem(at: fileURL(page.id, "state"))
    }

    /// Never in a device backup: the pages are local by promise.
    private func ensureDirectory() {
        guard !FileManager.default.fileExists(atPath: directory.path) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = directory
        try? target.setResourceValues(values)
    }

    /// Normal pages are written when they stay. Private pages only with
    /// "Keep private tabs" on, and then only their address and title: no
    /// website data, no picture, no history. The file is encrypted while the
    /// phone is locked and stays out of backups.
    private func persist() {
        let keepPrivate = PrivateTabsSettings.shared.keepTabs
        let saved = allPages.compactMap { page -> SavedPage? in
            // An essential's page starts over after the app quits.
            guard page.essentialID == nil, let url = page.url else { return nil }
            if page.model.isPrivate {
                guard keepPrivate, Self.isWebAddress(url) else { return nil }
                return SavedPage(
                    id: page.id, url: url, title: page.model.pageTitle, keptAt: page.keptAt ?? page.lastUsedAt,
                    lastUsedAt: page.lastUsedAt, privateDataID: nil, isPrivate: true
                )
            }
            guard let keptAt = page.keptAt else { return nil }
            return SavedPage(
                id: page.id, url: url, title: page.model.pageTitle, keptAt: keptAt,
                lastUsedAt: page.lastUsedAt, privateDataID: nil, isPrivate: nil
            )
        }
        ensureDirectory()
        guard let data = try? JSONEncoder().encode(saved) else { return }
        // The list in memory still holds; the next write tries again.
        try? data.write(
            to: directory.appendingPathComponent(Self.fileName),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
    }

    /// Writes the pages that stay down now, without waiting for the next
    /// change. Nothing is written away: what is on disk is replaced by what is
    /// here.
    func writeKeptPages() {
        persist()
    }

    /// Tabs from a backup: added after the open ones (an address already
    /// open is skipped), kept, and written down at once. The page on screen
    /// stays.
    func addRestoredTabs(_ tabs: [(url: URL, title: String)], isPrivate: Bool) {
        let open = Set(allPages.compactMap(\.url))
        let stamp = now()
        // Web pages only: a backup file could name anything.
        for tab in tabs where !open.contains(tab.url) && ["http", "https"].contains(tab.url.scheme?.lowercased() ?? "") {
            let model = makeModel(tab.url)
            model.restore(title: tab.title)
            // A restored private tab starts with empty website data.
            if isPrivate { model.makePrivate(UUID()) } else { model.markAddressAsVisited() }
            model.host = self
            model.allowsNormalTabs = allowsNormalTabs
            model.canSave = canSave
            allPages.append(OpenPage(id: UUID().uuidString, model: model, keptAt: stamp, lastUsedAt: stamp))
        }
        persist()
    }

    private struct SavedPage: Codable {
        let id: String
        let url: URL
        let title: String
        let keptAt: Date
        let lastUsedAt: Date
        /// A private page's own website data; absent for a normal page.
        let privateDataID: UUID?
        /// Written by builds before each private page had a store of its own.
        let isPrivate: Bool?
    }

    private static let fileName = "pages.json"

    private static func read(from directory: URL) -> [SavedPage] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)) else { return [] }
        // A damaged file loses the list, not the app.
        return (try? JSONDecoder().decode([SavedPage].self, from: data)) ?? []
    }

    private static func isWebAddress(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
