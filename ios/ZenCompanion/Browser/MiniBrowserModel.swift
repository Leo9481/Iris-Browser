import AVFoundation
import Foundation
import Observation
import SwiftUI
import WebKit

/// Page-tool rules for the bottom browser card.
///
/// Android port: copy these constants into `MiniBrowserViewModel` rather than
/// inventing new ones from the layout. Zoom is a fraction of 1.0 (1.0 = 100%),
/// clamped to 0.5...2.0 in steps of 0.1. Forward is visible only when the page
/// can go forward and the address field is not being edited.
enum MiniBrowserTools {
    static let zoomMin = 0.5
    static let zoomMax = 2.0
    static let zoomStep = 0.1
    static let defaultZoom = 1.0

    static func clampedZoom(_ value: Double) -> Double {
        let steps = (value / zoomStep).rounded()
        let stepped = steps * zoomStep
        let clamped = min(zoomMax, max(zoomMin, stepped))
        return (clamped * 100).rounded() / 100
    }

    static func zoomPercentLabel(_ value: Double) -> String {
        "\(Int((clampedZoom(value) * 100).rounded()))%"
    }

    static func canZoomIn(_ value: Double) -> Bool {
        clampedZoom(value) < zoomMax - 0.001
    }

    static func canZoomOut(_ value: Double) -> Bool {
        clampedZoom(value) > zoomMin + 0.001
    }

}

/// The bottom bar's hide-on-scroll rule.
///
/// Only the reader's own scrolling may tuck the bar away. A back or forward
/// restore, a layout change, the chrome's own clearance or a page's script
/// moves the offset without a finger; none of those may hide the bar, they
/// only become the new baseline.
///
/// Android port: `barScrollStep` in `ui/screens/MiniBrowserWebView.kt`.
enum MiniBrowserBarScroll {
    /// What one offset change does to the bar.
    enum Decision: Equatable {
        case keep
        case show
        case hide
    }

    /// The decision for one offset change, with the downward travel to carry
    /// into the next event.
    static func decision(
        delta: CGFloat,
        scrollY: CGFloat,
        viewportHeight: CGFloat,
        contentHeight: CGFloat,
        downRun: CGFloat,
        isUserDriven: Bool
    ) -> (decision: Decision, downRun: CGFloat) {
        // A navigation's restored offset is not the reader scrolling.
        guard isUserDriven else { return (.keep, 0) }
        // A short page, or the very top of a long one, always keeps the bar.
        guard contentHeight - viewportHeight > 60, scrollY > 40 else { return (.show, 0) }
        if delta > 0.5 {
            let run = downRun + delta
            return (run > 24 && scrollY > 80 ? .hide : .keep, run)
        }
        if delta < -2 { return (.show, 0) }
        return (.keep, downRun)
    }

    /// Whether a scroll view's offset move comes from the reader: a drag, or
    /// the deceleration that follows one.
    static func isReaderScroll(isDragging: Bool, isDecelerating: Bool) -> Bool {
        isDragging || isDecelerating
    }
}

/// The pull-to-refresh spinner's contrast.
///
/// The spinner sits on the page, not on the app's chrome, so its tint follows
/// the page's own colour: a dark spinner on a light page, a light one on a
/// dark page. A page with no known colour gets a mid grey that reads on both
/// white and black.
///
/// Android port: `pullRefreshTint` in `ui/screens/MiniBrowserWebView.kt`.
enum MiniBrowserRefresh {
    /// The spinner's tint over a page of the given brightness; nil means the
    /// page has no colour the spinner could follow.
    static func spinnerTint(pageIsDark: Bool?) -> UIColor {
        switch pageIsDark {
        case .some(true): return UIColor(white: 0.92, alpha: 1)
        case .some(false): return UIColor(white: 0.22, alpha: 1)
        case .none: return UIColor(white: 0.55, alpha: 1)
        }
    }
}

/// Page zoom inside a loaded document.
///
/// A browser's page zoom reflows the page: the layout viewport narrows, text
/// wraps earlier, and images scale with it, so nothing runs off the screen.
/// Setting CSS `zoom` on the root element does exactly that in both web views.
/// `WKWebView.pageZoom` looks like the native answer but does not: WebKit
/// scales the rendered page and leaves the layout width alone, so a zoomed-in
/// page just runs off the right edge. Android's `WebSettings.textZoom` is no
/// better - it grows fonts only and leaves images and spacing at their size.
///
/// Android port: `PageZoomScript.source` in
/// `ui/screens/MiniBrowserWebView.kt` builds the same function.
enum PageZoomScript {
    /// Applies [zoom] (1.0 = 100%) to the document that is already loaded.
    /// Idempotent, so it is safe to run again after every navigation.
    static func source(for zoom: Double) -> String {
        let body = abs(zoom - MiniBrowserTools.defaultZoom) <= 0.001
            ? "root.style.removeProperty('zoom');"
            : "root.style.zoom = '\(String(format: "%.2f", zoom))';"
        return """
        (function () {
          // Only the top document: an embedded frame is already scaled with
          // its parent's layout, and zooming it again would double the size.
          try {
            if (window.self !== window.top) return;
          } catch (e) {
            return;
          }
          function apply() {
            var root = document.documentElement;
            if (!root) return;
            \(body)
          }
          if (document.documentElement) apply();
          else document.addEventListener('DOMContentLoaded', apply, false);
        })()
        """
    }
}

/// One block of extracted article text, in document order.
struct ReaderBlock: Equatable, Identifiable {
    let id: Int
    /// Lowercase source tag: "h1"…"h6", "p", "li", "blockquote", "pre".
    let kind: String
    let text: String
}

/// A page lifted into a plain reading view.
struct ReaderArticle: Equatable {
    let title: String
    let site: String
    let byline: String
    let blocks: [ReaderBlock]
}

/// Finds the article on a page and returns it as text. The script runs inside
/// the page, so it stays self-contained and ES5-only: WKWebView here and
/// Android's WebView evaluate the same source.
enum ReaderExtractor {
    static let script = #"""
    (function () {
      var BLOCK_SELECTOR = 'h1,h2,h3,h4,h5,h6,p,li,blockquote,pre';
      var NOISE = { NAV: 1, ASIDE: 1, FOOTER: 1, HEADER: 1, FORM: 1, BUTTON: 1, DIALOG: 1 };
      // ARIA landmarks that are chrome around an article, not the article.
      var NOISE_ROLES = { banner: 1, complementary: 1, navigation: 1, contentinfo: 1, search: 1, menu: 1, menubar: 1, dialog: 1, alertdialog: 1 };
      // Chrome headings that survive the noise filter but say nothing in a reader.
      var JUNK_HEADINGS = { contents: 1, 'table of contents': 1, 'inhaltsverzeichnis': 1, inhalt: 1, menu: 1, navigation: 1 };

      function textOf(el) {
        if (!el) return '';
        var raw = el.innerText;
        if (raw === undefined || raw === null) raw = el.textContent || '';
        return String(raw).replace(/\s+/g, ' ').trim();
      }

      function isVisible(el) {
        try {
          var s = window.getComputedStyle(el);
          if (!s) return true;
          if (s.display === 'none' || s.visibility === 'hidden') return false;
          if (parseFloat(s.opacity) === 0) return false;
        } catch (e) {}
        return true;
      }

      function role(el) {
        var explicit = el.getAttribute && el.getAttribute('role');
        return explicit ? String(explicit).toLowerCase() : '';
      }

      // Cookie walls, donation banners and newsletter pop-ups paint over the
      // article, and their text often outscores the real one. Everything
      // pinned to the viewport is chrome, never the story. Memoised per run:
      // thousands of candidates share the same ancestors, and
      // getComputedStyle is the expensive part of this pass.
      var overlayMemo = new Map();
      function isOverlay(el) {
        if (overlayMemo.has(el)) return overlayMemo.get(el);
        var pinned = false;
        try {
          var s = window.getComputedStyle(el);
          if (s && (s.position === 'fixed' || s.position === 'sticky')) pinned = true;
        } catch (e) {}
        if (!pinned && el !== document.body && el.parentElement) pinned = isOverlay(el.parentElement);
        overlayMemo.set(el, pinned);
        return pinned;
      }

      // Landmarks and overlays that are not the article: walking up from a
      // block (or a candidate container) tells us whether it belongs to one.
      function inNoiseChrome(el, stopAt) {
        var node = el;
        while (node && node !== stopAt) {
          if (NOISE_ROLES[role(node)]) return true;
          if (node.getAttribute && node.getAttribute('aria-hidden') === 'true') return true;
          node = node.parentElement;
        }
        return false;
      }

      function linkShare(el) {
        var total = textOf(el).length;
        if (total === 0) return 1;
        var links = el.querySelectorAll('a');
        var len = 0;
        for (var i = 0; i < links.length; i++) len += textOf(links[i]).length;
        return len / total;
      }

      function meta(selector) {
        var el = document.querySelector(selector);
        if (!el) return '';
        var value = el.content !== undefined && el.content !== null ? el.content : textOf(el);
        return String(value).replace(/\s+/g, ' ').trim();
      }

      var candidates = document.querySelectorAll('article, main, [role="main"], section, div, td');
      function collect(skipChrome) {
        var scored = [];
        for (var i = 0; i < candidates.length; i++) {
          var el = candidates[i];
          if (!isVisible(el)) continue;
          if (skipChrome && (isOverlay(el) || inNoiseChrome(el, document.body))) continue;
          var length = textOf(el).length;
          if (length < 300) continue;
          var share = linkShare(el);
          if (share > 0.6 && length < 2000) continue;
          scored.push({ el: el, length: length, score: length - 1.2 * length * share + 30 * el.querySelectorAll('p').length });
        }
        return scored;
      }

      // Overlay filtering is the usual answer, but a site that pins its whole
      // layout (an app shell) would then have no candidates at all: fall back
      // to the unfiltered scan rather than declaring the page unreadable.
      var scored = collect(true);
      if (scored.length === 0) scored = collect(false);
      if (scored.length === 0) return null;

      var longest = 0;
      for (var l = 0; l < scored.length; l++) {
        if (scored[l].length > longest) longest = scored[l].length;
      }

      var winner = scored[0];
      for (var s = 1; s < scored.length; s++) {
        if (scored[s].score > winner.score) winner = scored[s];
      }

      // The whole page usually wins on raw text. Prefer the most nested
      // container that still holds nearly all of it, so the article body wins
      // over the shell around it.
      var chosen = winner.el;
      var deepest = -1;
      for (var c = 0; c < scored.length; c++) {
        if (scored[c].length < longest * 0.85) continue;
        var depth = 0;
        var node = scored[c].el;
        while (node) { depth++; node = node.parentElement; }
        if (depth > deepest) { deepest = depth; chosen = scored[c].el; }
      }

      function insideNoise(el) {
        var p = el.parentElement;
        while (p && p !== chosen) {
          if (NOISE[(p.tagName || '').toUpperCase()]) return true;
          if (NOISE_ROLES[role(p)]) return true;
          if (p.getAttribute && p.getAttribute('aria-hidden') === 'true') return true;
          p = p.parentElement;
        }
        return false;
      }

      function insideBlock(el) {
        var p = el.parentElement;
        while (p && p !== chosen) {
          var tag = (p.tagName || '').toLowerCase();
          if (tag === 'li' || tag === 'blockquote' || tag === 'pre' || tag === 'figcaption') return true;
          p = p.parentElement;
        }
        return false;
      }

      var blocks = [];
      var nodes = chosen.querySelectorAll(BLOCK_SELECTOR);
      for (var b = 0; b < nodes.length; b++) {
        var node = nodes[b];
        if (!isVisible(node)) continue;
        if (insideNoise(node) || insideBlock(node)) continue;
        var text = textOf(node);
        if (text.length < 2) continue;
        if (linkShare(node) > 0.7) continue;
        var tag = node.tagName.toLowerCase();
        if (tag === 'h1' || tag === 'h2' || tag === 'h3') {
          if (JUNK_HEADINGS[text.toLowerCase()]) continue;
        }
        blocks.push({ kind: tag, text: text });
      }

      var merged = [];
      for (var m = 0; m < blocks.length; m++) {
        var previous = merged[merged.length - 1];
        if (previous && previous.text === blocks[m].text) continue;
        merged.push(blocks[m]);
      }
      if (merged.length === 0) return null;

      var title = meta('meta[property="og:title"]') || meta('meta[name="twitter:title"]');
      if (!title) {
        var heading = document.querySelector('h1');
        title = heading ? textOf(heading) : '';
      }
      if (!title) title = String(document.title || '').trim();

      var byline = meta('meta[name="author"]') || meta('meta[property="article:author"]');
      if (!byline) {
        var author = document.querySelector('[rel="author"], .author, .byline');
        if (author) byline = textOf(author).slice(0, 80);
      }

      var site = meta('meta[property="og:site_name"]') || location.hostname.replace(/^www\./, '');

      return { title: title, site: site, byline: byline, blocks: merged };
    })()
    """#

    /// The script wrapped so the page hands back one JSON string.
    static var jsonScript: String { "JSON.stringify(\(script))" }

    /// Parses the page's payload. Nil means the page has no article to lift.
    static func article(from payload: String?) -> ReaderArticle? {
        guard let payload, let data = payload.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let entries = raw["blocks"] as? [[String: Any]] ?? []
        let blocks = entries.enumerated().compactMap { index, entry -> ReaderBlock? in
            guard let text = entry["text"] as? String, !text.isEmpty else { return nil }
            return ReaderBlock(id: index, kind: (entry["kind"] as? String) ?? "p", text: text)
        }
        guard !blocks.isEmpty else { return nil }
        return ReaderArticle(
            title: (raw["title"] as? String) ?? "",
            site: (raw["site"] as? String) ?? "",
            byline: (raw["byline"] as? String) ?? "",
            blocks: blocks
        )
    }
}

/// One row of the address field's list: a page from the history, or a phrase
/// the engine suggests. The id is the row's own content, so a row that stays
/// in the list keeps its identity when the rows around it change.
struct AddressSuggestion: Identifiable, Equatable {
    /// The page the row opens, or nil for a search phrase.
    let visit: BrowserVisit?
    /// What the row prints: the page's name, or the phrase itself.
    let text: String

    var id: String { visit.map { "history:\($0.url)" } ?? "search:\(text)" }

    static func page(_ visit: BrowserVisit) -> AddressSuggestion {
        AddressSuggestion(visit: visit, text: visit.title.isEmpty ? visit.host : visit.title)
    }

    static func phrase(_ text: String) -> AddressSuggestion {
        AddressSuggestion(visit: nil, text: text)
    }
}

/// State owner for the mini-browser: web-view progress/URL state fed by KVO,
/// the address field text, URL/search resolution and the pin-save banner state
/// machine. Replaces the former `MiniBrowserState` + view state in
/// `MiniBrowserView`.
@MainActor
@Observable
final class MiniBrowserModel {
    // MARK: Web-view state (updated by `MiniBrowserRepresentable`'s KVO)
    var currentURL: URL?
    var pageTitle: String = ""
    var isLoading: Bool = false
    var estimatedProgress: Double = 0.0
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var themeColor: Color?
    /// The colour along the page's sides (see
    /// `MiniBrowserWebDriver.pageSideColorScript`), for the strips beside it
    /// sideways.
    private(set) var sideColor: UIColor?
    /// The page has the camera (a call, say).
    var isUsingCamera = false {
        didSet { if !isUsingCamera { BackFlash.shared.cameraStopped(for: self) } }
    }
    /// The back camera's flash, turned on from the menu (`BackFlash`).
    var backFlashOn = false

    /// Expanded page menu on the bottom card.
    var menuExpanded = false
    /// The system find bar is up. It brings its own field and buttons, so the
    /// browser's bar and dock step aside until it is gone.
    private(set) var findBarShown = false
    /// The page's video player fills the screen in the browser's own
    /// fullscreen (YouTube's, see `YouTubeFullscreen`).
    var videoFullscreen = false

    /// Takes the page's player out of the browser's fullscreen.
    func exitVideoFullscreen() {
        guard videoFullscreen else { return }
        webView?.evaluateJavaScript(YouTubeFullscreen.exitScript, in: nil, in: .page, completionHandler: nil)
    }
    /// Reading view: the article lifted out of the page, or nil for the page
    /// itself. The script below finds it; a page without an article returns nil.
    private(set) var readerArticle: ReaderArticle?
    /// A reader extraction is in flight (the row shows a spinner).
    private(set) var readerLoading = false
    /// Bumped when the reader closes or the page moves on, so an answer for a
    /// page the reader has left cannot open it.
    @ObservationIgnored private var readerRequest = 0
    /// The page scrolled down far enough to tuck the bottom bar away. Fed by
    /// the web view; the view ANDs it with the states that must keep the bar
    /// (editing the address, an open menu, a live toast).
    private(set) var scrollHidesBar = false
    /// Session-only. Navigations request the desktop version of the site. On
    /// by default on iPad, as in Safari there: a large screen gets the full
    /// site, and the menu's switch turns it off for the mobile one.
    var requestsDesktopSite: Bool { desktopChoice ?? Self.defaultsToDesktop(wide: windowIsWide) }

    /// iPad: desktop sites in any window, Split View included. iPhone
    /// (an iPhone Duo too): by the window, so the Duo's inner display gets
    /// desktop sites and its outer display, like any phone, mobile ones.
    static func defaultsToDesktop(wide: Bool) -> Bool {
        PageGridGeometry.isPhone ? wide : true
    }

    /// The menu's Desktop site switch, once the reader has used it on this
    /// page; until then the window decides.
    private var desktopChoice: Bool?

    /// The window is wide (regular width): an iPad, or an iPhone Duo open on
    /// its inner display. Set by the page's view from its size class, during
    /// its update: so it notifies no view (a write there would make SwiftUI
    /// draw again). The menu reads the result whenever it opens.
    @ObservationIgnored var windowIsWide = MiniBrowserModel.lastWindowIsWide {
        didSet {
            guard windowIsWide != oldValue else { return }
            Self.lastWindowIsWide = windowIsWide
            // The next load follows the new width; nothing reloads by itself.
            if desktopChoice == nil { applyWebpagePreferences() }
        }
    }

    /// The width class seen last, for a page created before its view.
    static var lastWindowIsWide = false

    /// This tab's autofill bridge, notified when conditional passkeys arrive.
    @ObservationIgnored weak var pageAutofill: PageAutofill?

    /// The phone's desktop mode: a desktop site laid out at 980 px in a
    /// phone's narrow window. iPad's desktop mode, and a wide window's,
    /// already lay the page out at the window's width.
    private var usesDesktopViewport: Bool {
        requestsDesktopSite && !windowIsWide && PageGridGeometry.isPhone
    }
    /// 1.0 is 100%. Always inside `MiniBrowserTools` limits.
    private(set) var pageZoom: Double = MiniBrowserTools.defaultZoom

    /// The web view and zoom last written into a document, so repeated view
    /// updates do not re-run the zoom script.
    @ObservationIgnored private weak var zoomedWebView: WKWebView?
    @ObservationIgnored private var appliedPageZoom: Double?

    /// A private page's own website data, which no other page sees; nil for
    /// a normal page. A private page leaves no history. Chosen while the page
    /// is still new, before anything has loaded in it; it stays like any other.
    private(set) var privateDataID: UUID?
    var isPrivate: Bool { privateDataID != nil }

    /// The page's live web view; nil while the page sleeps. Owned here, not by
    /// the view, so the page survives being off screen.
    var webView: WKWebView?
    /// Keeps the delegates alive with the web view.
    @ObservationIgnored private var driver: MiniBrowserWebDriver?
    /// The open pages this page belongs to; nil outside the browser.
    @ObservationIgnored weak var host: MiniBrowserPageHost?

    // MARK: Address field
    var addressText: String = ""
    /// Suggestions for the text being typed. Empty hides the list.
    var suggestions: [String] = []
    /// Pages from the history for the same text, above the suggestions.
    var historySuggestions: [BrowserVisit] = []
    /// What the panel draws, as one ordered array: the history matches first,
    /// then the engine's phrases the history does not already name. Worked out
    /// from both parts every time it is read, so an answer that arrives late
    /// can only add rows: it can never take the pages on screen away.
    var suggestionRows: [AddressSuggestion] {
        let rows = historySuggestions.map(AddressSuggestion.page)
        // The history row already prints the page's name and address, so a
        // phrase that repeats either one is the same row twice.
        var named = Set(historySuggestions.flatMap {
            [$0.title.lowercased(), $0.displayAddress.lowercased()]
        })
        let unseen = suggestions.filter { named.insert($0.lowercased()).inserted }
        return rows + SearchSuggestions.fitting(unseen, beside: rows.count).map(AddressSuggestion.phrase)
    }

    /// Set while a suggestion was just chosen or the field was submitted, so
    /// the text change that follows does not send another suggest request.
    @ObservationIgnored private var suggestionsSuspended = false
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    @ObservationIgnored private var suggestionGeneration = 0

    // MARK: Error panel
    /// Set while a panel covers the web view because the page couldn't load.
    private(set) var pageError: BrowserPageError?
    /// The address that failed. The address bar, Safari and the panel's
    /// buttons act on it rather than on the page underneath.
    private(set) var failedURL: URL?

    // MARK: Page state
    /// `canGoBack` starts over with the next web view; a sleeping page still
    /// remembers having been browsed.
    private(set) var sleptWithBackHistory = false
    /// Short-lived message for a refusal or a dead end (no spaces to pin to,
    /// no article to read). Rendered in the same bottom toast as the banner.
    var pinNotice: String?
    /// The page's open questions, oldest first. The view shows the first.
    private(set) var dialogs: [BrowserDialog] = []
    /// SF Symbol shown with `pinNotice`.
    private(set) var pinNoticeSymbol = "pin.slash.fill"

    // MARK: Content blocking
    /// Ads and trackers blocked on the current page (close, not exact, on iOS).
    private(set) var blockedCount = 0
    /// The page was reloaded once with nothing blocked.
    private(set) var showingOriginal = false
    /// The site's own blocking switches, as a page inside the open menu.
    var menuSiteSettings = false
    /// Bumped when dark mode for websites changes, so the menu's switches,
    /// which read a stored setting, redraw.
    var darkModeGeneration = 0
    /// Page translation (see `PageTranslation.swift`).
    var translation: PageTranslationState = .original
    /// Text waiting for a translation session; the view hands one over.
    var translationJob: PageTranslationJob?
    /// Text the translated page adds later, on its way to the open session.
    @ObservationIgnored var translationFeed: AsyncStream<PageTextBatch>.Continuation?
    /// Text already translated in this job, by its original: a feed adds the
    /// same labels ("Reply", "Like") over and over, and each is asked for once.
    @ObservationIgnored var translationMemo: [String: String] = [:]
    @ObservationIgnored var translationMemoJob: UUID?
    /// Automatic translation looked at this document already.
    @ObservationIgnored var autoTranslateChecked = false
    @ObservationIgnored private var originalPage: URL?
    @ObservationIgnored private var countedResources = Set<String>()
    /// Reported addresses looked at for this document, counted or not.
    @ObservationIgnored private var checkedResources = 0
    @ObservationIgnored private var appliedBlocking: BlockingConfiguration?
    /// Whether the scripts on the web view include the desktop viewport.
    @ObservationIgnored private var appliedDesktopViewport = false
    /// Whether the scripts on the web view include website dark mode.
    @ObservationIgnored private var appliedDarkMode: Bool?
    @ObservationIgnored private var appliedScriptlets: String?
    /// What the fingerprint shield on the web view does for the VPN.
    @ObservationIgnored private var appliedShield: FingerprintShield.Settings?
    /// Whether the page's scripts were set up for a site that skips the VPN.
    @ObservationIgnored private var appliedVPNSkip: Bool?
    /// The userscripts on the web view: which ones, and the store's
    /// revision they were made from (their saved values go in with them).
    @ObservationIgnored private var appliedUserScripts: UserScriptKey?
    /// The address of the load about to start, for its userscripts.
    @ObservationIgnored private var userScriptPageURL: URL?
    /// A `.user.js` address the reader chose to see as code.
    @ObservationIgnored var userScriptShownAsCode: URL?
    /// The userscript bridges on the web view's content controller.
    @ObservationIgnored var userScriptBridges = UserScriptInjection.Bridges()
    /// A userscript waiting on the review sheet.
    var userScriptReview: UserScriptDraft?
    /// Videos, sounds and streams this page loaded, for the menu's
    /// "Videos on this page" (see `PageMedia`).
    var pageMedia: [DetectedMedia] = []
    /// The media and link sheet is up.
    var showsPageMedia = false
    @ObservationIgnored let blocker: ContentBlocker

    /// Scroll offset captured when the reader asked for a reload.
    @ObservationIgnored private var reloadScrollY: CGFloat?
    @ObservationIgnored private var pinNoticeDismissTask: Task<Void, Never>?

    private(set) var initialURL: URL?
    private let urlOpener: URLOpening
    private let searchEngine: SearchEngineProviding
    private let haptics: HapticsPlaying
    private let preferences: PreferencesStoring
    /// Whether this account can write normal tabs at all. Without it the save
    /// row offers pinned only, like the share sheet.
    var allowsNormalTabs: Bool
    /// Whether saving into a space is offered at all. Signed out there is no
    /// space to save to, so the pin control and every pin path stay off.
    var canSave = true
    private let suggestionClient: SearchSuggestionFetching
    /// The phone's answers, or this private page's own.
    private(set) var sitePermissions: SitePermissionStore
    @ObservationIgnored private let savedSitePermissions: SitePermissionStore
    private let history: BrowserHistoryStore
    /// The address last put in the history.
    @ObservationIgnored private var lastRecordedVisit: String?
    private let suggestionDebounce: Duration

    init(
        initialURL: URL?,
        urlOpener: URLOpening = AppServices.urlOpener,
        searchEngine: SearchEngineProviding = AppServices.searchEngine,
        haptics: HapticsPlaying = AppServices.haptics,
        preferences: PreferencesStoring = AppServices.preferences,
        allowsNormalTabs: Bool = false,
        suggestionClient: SearchSuggestionFetching = LiveSearchSuggestionClient(),
        suggestionDebounce: Duration = SearchSuggestions.debounce,
        blocker: ContentBlocker = .shared,
        sitePermissions: SitePermissionStore = .shared,
        history: BrowserHistoryStore = .shared
    ) {
        self.history = history
        self.initialURL = initialURL
        self.sitePermissions = sitePermissions
        savedSitePermissions = sitePermissions
        self.blocker = blocker
        self.urlOpener = urlOpener
        self.searchEngine = searchEngine
        self.haptics = haptics
        self.preferences = preferences
        self.allowsNormalTabs = allowsNormalTabs
        self.suggestionClient = suggestionClient
        self.suggestionDebounce = suggestionDebounce
    }

    /// The persisted "save shared tabs as" choice. AppGroup first, standard
    /// fallback; unknown values mean `.pinned`.
    var saveKind: SaveKind { Self.storedSaveKind(preferences) }

    /// Same read for callers without a browser, such as the home list.
    static func storedSaveKind(_ preferences: PreferencesStoring) -> SaveKind {
        let key = PreferenceKeys.saveKind
        if let raw = preferences.string(key, scope: .appGroup), let value = SaveKind(rawValue: raw) {
            return value
        }
        if let raw = preferences.string(key, scope: .standard), let value = SaveKind(rawValue: raw) {
            return value
        }
        return .pinned
    }

    /// A new tab opens with the search field focused instead of loading a page.
    var opensWithSearch: Bool { initialURL == nil && currentURL == nil && failedURL == nil }

    /// The page's own address, leaving out what the address field holds. Nil
    /// for a new page nothing has loaded in yet.
    var pageURL: URL? { currentURL ?? initialURL }

    // MARK: - URL resolution

    /// Precedence: live page URL → the web view's URL → the initial URL →
    /// whatever the address field currently resolves to.
    var effectiveURL: URL? {
        if pageError != nil, let failedURL {
            return failedURL
        }
        if let current = currentURL {
            return current
        }
        if let webURL = webView?.url {
            return webURL
        }
        if let initialURL {
            return initialURL
        }
        return BrowserInput.resolve(addressText, engine: searchEngine.current)
    }

    /// Host shown in the address field and under the page title. Empty when
    /// nothing is loaded.
    var pageHost: String {
        guard let url = effectiveURL else { return "" }
        return BrowserInput.displayText(for: url)
    }

    var canZoomIn: Bool { MiniBrowserTools.canZoomIn(pageZoom) }
    var canZoomOut: Bool { MiniBrowserTools.canZoomOut(pageZoom) }
    /// The percent readout doubles as "back to 100%" once the page is zoomed.
    var canResetZoom: Bool { abs(pageZoom - MiniBrowserTools.defaultZoom) > 0.001 }

    // MARK: - Loading

    func loadInitial() {
        if let initialURL {
            load(url: initialURL)
            addressText = BrowserInput.displayText(for: initialURL)
        }
    }

    // MARK: - Web view lifecycle

    /// Takes on a new web view. The page's own settings go on it first.
    func adopt(_ webView: WKWebView, driver: MiniBrowserWebDriver) {
        self.webView = webView
        self.driver = driver
        applyWebpagePreferences()
        // A woken page brings its colour along: the new control starts on it.
        updateRefreshTint()
    }

    /// Turns a new page private or back. Its web view belongs to the other
    /// kind of website data, so a fresh one takes its place.
    func setPrivate(_ on: Bool) {
        guard isPrivate != on, opensWithSearch else { return }
        let previous = privateDataID
        makePrivate(on ? UUID() : nil)
        if webView != nil {
            sleep()
            wake()
        }
        // Nothing has loaded in it, and no popup of a new page can share it.
        if let previous { PrivateBrowsing.discard(previous) }
    }

    /// A page opened from a private one is private too, with data of its own.
    /// A popup shares its opener's: its sign-in is for that page.
    func inheritPrivacy(from opener: MiniBrowserModel?, sharingData: Bool) {
        guard let id = opener?.privateDataID else { return }
        makePrivate(sharingData ? id : UUID())
    }

    /// A private page read back as the app starts, or made private now. Its
    /// answers to sites live in memory only, its own.
    func makePrivate(_ id: UUID?) {
        privateDataID = id
        sitePermissions = id == nil ? savedSitePermissions : SitePermissionStore.inMemory()
    }

    /// Gives the page a web view again: from [history] when there is one, at
    /// its last address otherwise. Nothing happens to a page that is awake.
    func wake(history: Any? = nil) {
        guard webView == nil else { return }
        let view = MiniBrowserWebDriver.attach(to: self)
        // A restored page can start without asking the navigation delegate
        // first, so its lists and scripts go on before the state comes back.
        if let url = pageURL { prepareBlocking(for: url) }
        if let history {
            view.interactionState = history
        } else if let url = pageURL {
            load(url: url)
        }
        if let url = pageURL { addressText = BrowserInput.displayText(for: url) }
    }

    /// Lets the web view go and returns its history, so `wake` can bring it
    /// back. The title, address and page settings stay on the model.
    @discardableResult
    func sleep() -> Any? {
        guard let webView else { return nil }
        let history = webView.interactionState
        webView.stopLoading()
        let controller = webView.configuration.userContentController
        controller.removeAllScriptMessageHandlers()
        // The handlers in Z-Browser's own worlds too, so none keeps the page.
        for world in [
            PageSound.world, PageTranslationScript.world, BlockedResourceReport.world,
            AutofillBridge.world, WKContentWorld.defaultClient,
        ] {
            controller.removeAllScriptMessageHandlers(from: world)
        }
        for id in userScriptBridges.ids {
            controller.removeAllScriptMessageHandlers(from: UserScriptInjection.world(for: id))
        }
        userScriptBridges = UserScriptInjection.Bridges()
        webView.removeFromSuperview()
        self.webView = nil
        driver = nil
        // The next web view starts without the lists and without the zoom.
        appliedBlocking = nil
        appliedDarkMode = nil
        appliedScriptlets = nil
        appliedShield = nil
        appliedVPNSkip = nil
        appliedUserScripts = nil
        zoomedWebView = nil
        appliedPageZoom = nil
        reloadScrollY = nil
        isLoading = false
        estimatedProgress = 0
        // The questions went with the page; dropping them answers WebKit.
        dialogs = []
        findBarShown = false
        sleptWithBackHistory = canGoBack
        canGoBack = false
        canGoForward = false
        return history
    }

    /// The page left the screen: its sound stops with it.
    func didLeaveScreen() {
        webView?.pauseAllMediaPlayback(completionHandler: nil)
        collapseMenu()
        setScrollHidesBar(false)
    }

    /// Brings a page back from the list with what was saved about it.
    func restore(title: String) {
        pageTitle = title
    }

    /// For a page kept from an earlier run: coming back to it is not a visit.
    func markAddressAsVisited() {
        lastRecordedVisit = BrowserHistoryStore.address(of: pageURL)
    }

    func load(url: URL) {
        // A typed or synced mailto:/tel: is an explicit request to leave the
        // browser; the page navigation policy only lets taps through.
        guard BrowserNavigationPolicy.loadsInWebView(url) else {
            urlOpener.open(url)
            return
        }
        appLoadAt = CACurrentMediaTime()
        webView?.load(URLRequest(url: url))
    }

    /// Set while this page is a popup whose first page hasn't shown yet: the
    /// host of the page that opened it ("" when unknown). See `PopupBlocking`.
    @ObservationIgnored var popupOpenerHost: String?
    /// Set while this popup is a script's window that opened blank (not a
    /// tapped link, not sized like a sign-in): its first page must be on
    /// the opener's site or a sign-in page. Popunders open blank and send
    /// the window to the ad afterwards. See `PopupBlocking`.
    @ObservationIgnored var popupOpenedBlank = false
    /// When this page last opened a script's window. See `PopupBlocking.tabUnderTime`.
    @ObservationIgnored var scriptWindowOpenedAt: CFTimeInterval = 0
    /// The last blocked notice, so a page trying again and again shows it once.
    @ObservationIgnored private var lastBlockNotice: (text: String, at: CFTimeInterval)?
    /// The reader's last taps on links that show, from the page. See `LinkTaps`.
    @ObservationIgnored var linkTaps: [(url: URL, at: CFTimeInterval)] = []
    /// A window another page opened (`window.open`): a sign-in or payment
    /// window, which moves between sites on its own. See `PopupBlocking`.
    @ObservationIgnored var isPageWindow = false

    /// The page's bookmark in Raindrop, if it is saved there.
    var raindropID: Int?
    var raindropSaving = false
    @ObservationIgnored var raindropCheckedURL: URL?

    /// When the app itself last sent the page somewhere (the address bar, a
    /// synced tab, an allowed redirect): never a redirect to block.
    @ObservationIgnored var appLoadAt: CFTimeInterval = 0

    /// A link to another app: the small notice asks, and fades if ignored.
    func offerAppLink(_ url: URL, open: @escaping () -> Void) {
        showNotice(String(localized: "Open in \(Self.appName(for: url))?"), symbol: "arrow.up.forward.app", actionTitle: String(localized: "Open"), action: open)
    }

    /// A readable name for the app a link points to, from its scheme.
    private static func appName(for url: URL) -> String {
        guard let scheme = url.scheme?.lowercased() else { return "app" }
        if scheme.hasPrefix("itms") { return "App Store" }
        let known = ["fb": "Facebook", "instagram": "Instagram", "youtube": "YouTube", "twitter": "X", "whatsapp": "WhatsApp",
                     "tg": "Telegram", "spotify": "Spotify", "maps": "Maps", "comgooglemaps": "Google Maps"]
        if let name = known[scheme] { return name }
        return scheme.prefix(1).uppercased() + scheme.dropFirst()
    }

    /// A popup or redirect the page tried without a tap: a notice says so,
    /// with a button to go there after all.
    func showBlockedNavigation(to url: URL, popup: Bool) {
        let site = url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? url.absoluteString
        let text = popup ? "Popup blocked · \(site)" : "Redirect blocked · \(site)"
        let now = CACurrentMediaTime()
        if let last = lastBlockNotice, last.text == text, now - last.at < 3 { return }
        lastBlockNotice = (text, now)
        showNotice(text, symbol: "hand.raised.fill", actionTitle: String(localized: "Open")) { [weak self] in
            guard let self else { return }
            if popup {
                self.host?.openInNewPage(url, from: self)
            } else {
                self.load(url: url)
            }
        }
    }

    func reload(fromTop: Bool = false) {
        // After a failed load the web view still holds the old page;
        // reloading means trying the failed address again.
        if pageError != nil {
            retryFailedLoad()
            return
        }
        // Keep the reader where they were. WebKit's own restore can land at
        // the end of a long document, and a page with an anchor (`#cite_note…`)
        // jumps to it, which reads as "reload throws me to the bottom". A pull
        // starts at the top, so it asks for the top: leaving nothing to
        // restore would let WebKit's own landing place win.
        reloadScrollY = fromTop ? topScrollY : webView?.scrollView.contentOffset.y
        webView?.reload()
    }

    /// The page's top edge in the scroll view's offset. A top inset moves it
    /// below zero, so a literal 0 is not the top.
    private var topScrollY: CGFloat? {
        guard let scrollView = webView?.scrollView else { return nil }
        return -scrollView.adjustedContentInset.top
    }

    /// Puts the page back where it was before the reload, once the new
    /// document has laid out. Nil unless a reload is in flight.
    func restoreScrollAfterReload() {
        guard let y = reloadScrollY, let scrollView = webView?.scrollView else { return }
        reloadScrollY = nil
        // Everything above the top edge is out of bounds; the bottom stays
        // where the content ends.
        let topY = -scrollView.adjustedContentInset.top
        let maxY = max(topY, scrollView.contentSize.height - scrollView.bounds.height)
        let target = min(max(topY, y), maxY)
        guard abs(scrollView.contentOffset.y - target) > 1 else { return }
        scrollView.setContentOffset(
            CGPoint(x: scrollView.contentOffset.x, y: target),
            animated: false
        )
    }

    func stopLoading() {
        webView?.stopLoading()
    }

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func openCurrentInExternalBrowser() {
        if let url = effectiveURL {
            urlOpener.open(url)
        }
    }

    // MARK: - Page menu

    /// Opens the page menu only when there is a page to act on. Closing is
    /// always allowed.
    func toggleMenu() {
        if menuExpanded {
            collapseMenu()
            return
        }
        guard effectiveURL != nil else { return }
        menuExpanded = true
        haptics.selectionChanged()
    }

    func collapseMenu() {
        menuExpanded = false
        menuSiteSettings = false
    }

    /// Scroll-driven bar visibility. No-op when the value is unchanged so a
    /// long scroll does not re-render on every frame.
    func setScrollHidesBar(_ hidden: Bool) {
        guard scrollHidesBar != hidden else { return }
        scrollHidesBar = hidden
    }

    // MARK: - Reader

    /// Toggles the reading view. Leaves the page loaded, so closing it is
    /// instant and the page keeps its scroll position.
    func toggleReader() {
        if readerArticle != nil {
            closeReader()
            return
        }
        loadReader()
    }

    func closeReader() {
        readerRequest += 1
        readerLoading = false
        withAnimation(.easeInOut(duration: 0.2)) {
            readerArticle = nil
        }
    }

    private func loadReader() {
        guard let webView, webView.url != nil, !readerLoading else { return }
        readerLoading = true
        let request = readerRequest
        Task { @MainActor [weak self] in
            guard let self else { return }
            let payload = await self.pageScriptAnswer(ReaderExtractor.jsonScript, within: .seconds(5))
            // The page changed or the reader was closed while this ran, so the
            // article and the "no article" notice both belong to a page that
            // is no longer showing.
            guard request == self.readerRequest else { return }
            self.readerLoading = false
            guard let article = ReaderExtractor.article(from: payload) else {
                self.readerArticle = nil
                self.showNotice(
                    String(localized: "browser.reader_unavailable"),
                    symbol: "doc.plaintext"
                )
                return
            }
            withAnimation(.easeInOut(duration: 0.2)) {
                self.readerArticle = article
            }
        }
    }

    func setPageZoom(_ value: Double) {
        let next = MiniBrowserTools.clampedZoom(value)
        guard abs(next - pageZoom) > 0.001 else { return }
        pageZoom = next
        applyPageZoom()
    }

    /// Back to 100%, the way a browser resets its zoom.
    func resetPageZoom() {
        guard abs(pageZoom - MiniBrowserTools.defaultZoom) > 0.001 else { return }
        setPageZoom(MiniBrowserTools.defaultZoom)
    }

    func zoomIn() {
        guard canZoomIn else { return }
        setPageZoom(pageZoom + MiniBrowserTools.zoomStep)
        haptics.selectionChanged()
    }

    func zoomOut() {
        guard canZoomOut else { return }
        setPageZoom(pageZoom - MiniBrowserTools.zoomStep)
        haptics.selectionChanged()
    }

    func toggleDesktopSite() {
        desktopChoice = !requestsDesktopSite
        applyWebpagePreferences()
        haptics.selectionChanged()
        if webView?.url != nil {
            webView?.reload()
        }
    }

    /// System find bar. The page menu closes so the two bars do not stack.
    func presentFindOnPage() {
        collapseMenu()
        guard let webView else { return }
        webView.isFindInteractionEnabled = true
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
        findBarShown = true
        guard let miniWebView = webView as? MiniBrowserWebView else { return }
        miniWebView.findBarDidClose = { [weak self] in
            guard let self, self.findBarShown else { return }
            self.findBarShown = false
        }
        // The find bar and the pull-to-refresh control share the top of the
        // page; the control waits until the bar is gone.
        miniWebView.findNavigatorDidPresent()
    }

    /// There is a page to print: it is loaded, nothing covers it, and it is
    /// not the reader.
    var canPrint: Bool {
        guard pageError == nil, readerArticle == nil else { return false }
        return pageURL != nil || webView?.url != nil
    }

    /// The system share sheet for the page. A printable page also hands its
    /// print formatter and job name over, so the sheet offers Print the way
    /// Safari's does.
    /// The system share sheet. The web view goes in too: an app with Apple's
    /// web-browser entitlement gets Add to Home Screen offered there.
    func presentShare() {
        guard let url = effectiveURL else { return }
        var items: [Any] = [url]
        if let webView, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            items.append(webView)
        }
        if canPrint, let webView {
            let info = UIPrintInfo(dictionary: nil)
            info.jobName = Self.printJobName(title: pageTitle, url: pageURL ?? webView.url)
            info.outputType = .general
            items += [info, webView.viewPrintFormatter()]
        }
        guard let presenter = BrowserDownloads.topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad shows the sheet as a popover; it points at the bottom bar.
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.maxY - 80,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = .down
        }
        presenter.present(sheet, animated: true)
    }

    /// What the print dialog calls the job: the page's name, or its host when
    /// the page has no title.
    static func printJobName(title: String, url: URL?) -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? (url?.host ?? "") : name
    }

    /// Copies the current page URL. Returns false when there is nothing to copy.
    @discardableResult
    func copyCurrentLink() -> Bool {
        guard let url = effectiveURL else { return false }
        UIPasteboard.general.url = url
        haptics.selectionChanged()
        return true
    }

    /// Keeps WebKit's desktop mode aligned with the model. Called again when
    /// the web view is (re)attached.
    func applyWebpagePreferences() {
        guard let webView else { return }
        webView.configuration.defaultWebpagePreferences.preferredContentMode =
            requestsDesktopSite ? .desktop : .mobile
        // The Safari-style app name carries `Mobile`, so desktop mode sends
        // a whole Mac user agent instead (see `BrowserNavigationPolicy`).
        webView.customUserAgent = requestsDesktopSite
            ? BrowserNavigationPolicy.desktopUserAgent(systemVersion: UIDevice.current.systemVersion)
            : nil
    }

    /// Puts the current zoom into the loaded document. A new document starts
    /// at 100%, so this runs again after every navigation (see
    /// `MiniBrowserRepresentable`). Skipped when the same web view already
    /// shows this zoom, so repeated SwiftUI updates cost nothing.
    func applyPageZoom(force: Bool = false) {
        guard let webView else { return }
        guard force || zoomedWebView !== webView || appliedPageZoom != pageZoom else { return }
        zoomedWebView = webView
        appliedPageZoom = pageZoom
        webView.evaluateJavaScript(PageZoomScript.source(for: pageZoom))
    }

    // MARK: - Address field intents

    func submitAddress() {
        suggestionsSuspended = true
        cancelSuggestionRequest()
        guard let url = BrowserInput.resolve(addressText, engine: searchEngine.current) else { return }
        load(url: url)
    }

    /// A tapped suggestion searches; only an explicit http(s) address loads
    /// directly (see `SearchSuggestions.target`).
    func selectSuggestion(_ suggestion: String) {
        suggestionsSuspended = true
        cancelSuggestionRequest()
        addressText = suggestion
        guard let url = SearchSuggestions.target(of: suggestion, engine: searchEngine.current) else { return }
        load(url: url)
    }

    /// A page from the history, picked while typing an address.
    func openVisit(_ visit: BrowserVisit) {
        suggestionsSuspended = true
        cancelSuggestionRequest()
        loadVisit(visit)
    }

    /// A page from the history, picked outside the address field.
    func loadVisit(_ visit: BrowserVisit) {
        guard let url = URL(string: visit.url) else { return }
        load(url: url)
    }

    /// Puts the page in the history. A reload, or a page coming back from
    /// sleep, is at the same address and so is no new visit.
    func recordVisit() {
        guard !isPrivate, pageError == nil, let address = BrowserHistoryStore.address(of: currentURL),
              address != lastRecordedVisit else { return }
        lastRecordedVisit = address
        history.record(currentURL, title: pageTitle)
    }

    /// Asks for suggestions when [isEditing] and the text is a search query.
    /// A URL, blank text, a custom engine, or a closed field sends nothing.
    func refreshSuggestions(isEditing: Bool) {
        if !isEditing || suggestionsSuspended {
            if !isEditing { suggestionsSuspended = false }
            cancelSuggestionRequest()
            return
        }
        // Keep the current list until the new answer arrives, so it does not
        // flicker on every keystroke.
        cancelSuggestionRequest(keepingList: true)
        // Local, so it answers right away and also for a typed address.
        let visits = history.suggestions(for: addressText, excluding: currentURL)
        animateSuggestions { historySuggestions = visits }
        guard let url = SearchSuggestions.requestURL(for: addressText, engine: searchEngine.current) else {
            animateSuggestions { suggestions = [] }
            return
        }
        let generation = suggestionGeneration
        let client = suggestionClient
        let debounce = suggestionDebounce
        suggestionTask = Task {
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
            }
            guard !Task.isCancelled, generation == suggestionGeneration else { return }
            do {
                let data = try await client.fetch(url)
                guard !Task.isCancelled, generation == suggestionGeneration else { return }
                let parsed = SearchSuggestions.parse(data)
                animateSuggestions { suggestions = parsed }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == suggestionGeneration else { return }
                animateSuggestions { suggestions = [] }
            }
        }
    }

    /// The list arrives on its own, so nobody else animates it. The change
    /// has to be one transaction for the whole screen: the column grows
    /// upwards as the list comes, and animated only from inside, its new
    /// place is taken at once and the address field jumps up and springs back.
    /// Short and ease-out, so a row never kicks the bar.
    private func animateSuggestions(_ change: () -> Void) {
        let motion: Animation = UIAccessibility.isReduceMotionEnabled
            ? .easeOut(duration: 0.12)
            : .easeOut(duration: 0.26)
        withAnimation(motion, change)
    }

    /// Test seam. Production never waits on the suggest request.
    func waitForSuggestions() async {
        await suggestionTask?.value
    }

    private func cancelSuggestionRequest(keepingList: Bool = false) {
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestionGeneration += 1
        if !keepingList {
            animateSuggestions {
                if !suggestions.isEmpty { suggestions = [] }
                if !historySuggestions.isEmpty { historySuggestions = [] }
            }
        }
    }

    /// Drops the previous page's title when the document changes.
    func updateCurrentURL(_ url: URL?) {
        if !PageTitle.sameDocument(currentURL, url) {
            pageTitle = ""
            // A fresh document starts at the top with the bar in place, and
            // ends the reading view.
            scrollHidesBar = false
            readerRequest += 1
            readerArticle = nil
            readerLoading = false
        }
        currentURL = url
        if url != nil { host?.pageDidChange(self) }
        // A single-page site changes its address without loading anything. The
        // web view is asked too: WebKit publishes its new address and its
        // loading state together, and the address can arrive first.
        if !isLoading, webView?.isLoading != true { recordVisit() }
    }

    /// Keeps a real document title. URL-shaped WebKit titles are ignored so
    /// they cannot replace the page name.
    func adoptPageTitle(_ raw: String) {
        guard let title = PageTitle.usable(raw, url: currentURL ?? webView?.url) else { return }
        pageTitle = title
        host?.pageDidChange(self)
        // A private page leaves no trace in the history, its titles included.
        if !isPrivate, let lastRecordedVisit, lastRecordedVisit == BrowserHistoryStore.address(of: currentURL) {
            history.updateTitle(title, of: lastRecordedVisit)
        }
    }

    func currentURLDidChange(_ url: URL?, isAddressFocused: Bool) {
        if let url {
            // A failed load puts the old page's address back; the bar keeps
            // showing the address that failed.
            if !isAddressFocused && pageError == nil {
                addressText = BrowserInput.displayText(for: url)
            }
        }
    }

    /// Full URL for the editor. Call only while no address field is first
    /// responder. Writing the focused field from the focus callback deadlocks
    /// the keyboard queue, and the scene-update watchdog kills the app.
    func prepareAddressForEditing() {
        guard let url = effectiveURL else { return }
        let full = url.absoluteString
        guard addressText != full else { return }
        addressText = full
    }

    /// Short host label for the collapsed bar. Call after the editor is gone.
    func restoreAddressDisplay() {
        guard let url = effectiveURL else { return }
        let display = BrowserInput.displayText(for: url)
        guard addressText != display else { return }
        addressText = display
    }

    // MARK: - Error panel

    /// A load failed before the page appeared.
    func loadDidFail(_ error: Error) {
        let nsError = error as NSError
        guard let kind = BrowserPageError.forLoadFailure(domain: nsError.domain, code: nsError.code) else {
            return
        }
        let failing = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
        pageError = kind
        failedURL = failing ?? webView?.url ?? currentURL
    }

    func webContentProcessDidTerminate() {
        pageError = .crashed
        failedURL = webView?.url ?? currentURL
    }

    /// A new page replaced whatever failed.
    func pageDidCommit() {
        raindropID = nil
        raindropCheckedURL = nil
        pageError = nil
        failedURL = nil
        countedResources.removeAll()
        checkedResources = 0
        blockedCount = 0
        resetTranslation()
        (webView as? MiniBrowserWebView)?.fillSuggestion = nil
    }

    // MARK: - Content blocking

    /// The page's host for blocking, or nil for a blank or non-web page.
    var blockingHost: String? {
        guard let url = effectiveURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url.host
    }

    var blockingCard: BlockingCard {
        BlockingCard.of(settings: blocker.settings, host: blockingHost, blockedCount: blockedCount, showingOriginal: showingOriginal)
    }

    /// A main-frame load is about to start: the lists and scripts for its site
    /// go on the web view first. Leaving the page shown as the original turns
    /// blocking back on.
    func prepareBlocking(for url: URL) {
        let page = Self.withoutFragment(url)
        if originalPage != nil, originalPage != page {
            originalPage = nil
            showingOriginal = false
        }
        userScriptPageURL = url
        applyBlocking(host: url.host)
    }

    /// Resources the page reported. WebKit doesn't say what it blocked, so the
    /// count is the reported resources an active list matches: the domain
    /// lists here, and (with Ads on for the site) the ad lists' full network
    /// rules in Brave's engine, path and type rules included.
    func resourcesLoaded(_ resources: [(url: String, type: String)], page: URL?) {
        guard originalPage == nil, let host = currentURL?.host, let page, page.host == host else { return }
        var unmatched: [(url: String, type: String)] = []
        for resource in resources where checkedResources < Self.maxCheckedResources {
            checkedResources += 1
            guard !countedResources.contains(resource.url), let url = URL(string: resource.url) else { continue }
            if blocker.blocks(url, pageHost: host) {
                countedResources.insert(resource.url)
            } else {
                unmatched.append(resource)
            }
        }
        if blockedCount != countedResources.count { blockedCount = countedResources.count }
        guard adBlockingApplies, !unmatched.isEmpty else { return }
        CosmeticEngine.shared.blocked(unmatched, page: page.absoluteString) { [weak self] hits in
            guard !hits.isEmpty else { return }
            Task { @MainActor in
                // Still the same page: a later one starts its own count.
                guard let self, self.currentURL?.host == host, self.originalPage == nil else { return }
                self.countedResources.formUnion(hits)
                if self.blockedCount != self.countedResources.count { self.blockedCount = self.countedResources.count }
            }
        }
    }

    func tapBlockingCard() {
        switch blockingCard {
        case .blocked:
            originalPage = currentURL.map(Self.withoutFragment)
            showingOriginal = true
            collapseMenu()
            reloadForBlocking()
        case .showingOriginal:
            originalPage = nil
            showingOriginal = false
            collapseMenu()
            reloadForBlocking()
        case .offForSite:
            openSiteSettings()
        case .hidden:
            break
        }
    }

    /// Opens the site's switches as a page inside the menu. The panel stays one
    /// surface instead of stacking a second sheet on top of it.
    func openSiteSettings() {
        menuExpanded = true
        menuSiteSettings = true
    }

    /// Back to the menu's own page. The menu stays open.
    func closeSiteSettings() {
        menuSiteSettings = false
    }

    /// A switch changed in Site Settings: the page reloads with it.
    func blockingSettingsDidChange() {
        reloadForBlocking()
    }

    /// The browser VPN connected or went off, or its video switch changed in
    /// the menu. A page whose privacy script no longer matches (the WebRTC
    /// block, the time zone, the video streams) reloads with the
    /// new one, so it doesn't carry on with the old route's. Pages asleep
    /// pick it up when they wake.
    func vpnRouteChanged() {
        guard webView != nil, let appliedShield,
              appliedShield != FingerprintShield.Settings.current(host: currentURL?.host)
                || appliedVPNSkip != BrowserVPN.shared.skipsNow(host: currentURL?.host) else { return }
        reloadForBlocking(newRoute: true)
    }

    /// "Skip the VPN on this site" changed in the menu: the page reloads
    /// on its new route (the others of the site with the notification).
    func vpnSkipChanged() {
        guard webView != nil else { return }
        reloadForBlocking(newRoute: true)
    }

    /// Sites a skipped site's player loads from, gathered on this site for
    /// one question. Kept by site, not address: a page's address may change
    /// while its player starts (animeunity's does), which dropped the
    /// question before it was asked.
    @ObservationIgnored private var vpnCompanions = (site: String?.none, owners: [String]())
    @ObservationIgnored private var vpnCompanionTask: Task<Void, Never>?

    /// The player of a site that skips the VPN loads from sites that don't
    /// yet: once they're all in, the reader is asked whether they skip it
    /// too, and the page reloads on a yes so the video comes through them.
    func vpnCompanionsFound(_ owners: [String]) {
        guard let site = currentURL?.host.map(BrowserVPN.siteKey) else { return }
        if vpnCompanions.site != site { vpnCompanions = (site, []) }
        for owner in owners where !vpnCompanions.owners.contains(owner) { vpnCompanions.owners.append(owner) }
        // One question for what comes in over a moment and a half: the wait
        // isn't started again by each new report, so a player that keeps
        // finding servers can't put the question off for ever.
        guard vpnCompanionTask == nil else { return }
        vpnCompanionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self else { return }
            self.vpnCompanionTask = nil
            guard self.currentURL?.host.map(BrowserVPN.siteKey) == site else { return }
            let host = site
            let owners = self.vpnCompanions.owners
            self.vpnCompanions.owners = []
            guard !owners.isEmpty else { return }
            // The first two by name: usually all there are.
            let names = owners.prefix(2).joined(separator: ", ") + (owners.count > 2 ? "\u{2026}" : "")
            self.showNotice(
                String(localized: "Video here also comes from \(names). Let it skip the VPN too?"),
                symbol: "arrow.triangle.branch",
                actionTitle: String(localized: "Skip VPN"),
                action: { [weak self] in
                    guard BrowserVPN.shared.addCompanions(owners, toSiteOf: host) else { return }
                    self?.reloadForBlocking(newRoute: true)
                },
                secondTitle: String(localized: "Not now"),
                secondAction: { BrowserVPN.shared.declineCompanions(owners, toSiteOf: host) }
            )
        }
    }

    /// Reloads with the page's current scripts. On a new route (through the
    /// VPN or around it), everything is fetched again rather than taken
    /// from the cache: what came the old way can be tied to its address
    /// (a video player's token), and fails on the new one until the app
    /// restarts.
    private func reloadForBlocking(newRoute: Bool = false) {
        userScriptPageURL = currentURL
        applyBlocking(host: currentURL?.host)
        if newRoute { webView?.reloadFromOrigin() } else { webView?.reload() }
    }

    private func applyBlocking(host: String?) {
        guard let controller = webView?.configuration.userContentController else { return }
        let configuration = blocker.configuration(host: host, original: originalPage != nil)
        let darkMode = WebsiteDarkMode.applies(to: host)
        // Sites with a dark look of their own show it, in private pages and
        // with dark mode for websites on.
        webView?.overrideUserInterfaceStyle = darkMode || isPrivate ? .dark : .unspecified
        // The site's scriptlets (uBlock Origin's, by the ad lists): they
        // differ from site to site, so a new site needs its own.
        let scriptlets = cosmeticFilteringApplies ? host.flatMap { CosmeticEngine.shared.scriptlets(forHost: $0) } : nil
        // The userscripts that may run on the page about to load.
        let userScriptStore = UserScriptStore.shared
        let userScripts = (userScriptPageURL ?? currentURL)
            .map { userScriptStore.scripts(forPageAt: $0, isPrivate: isPrivate) } ?? []
        let userScriptKey = UserScriptKey(ids: userScripts.map(\.id), revision: userScriptStore.revision)
        let shield = FingerprintShield.Settings.current(host: host)
        let vpnSkip = BrowserVPN.shared.skipsNow(host: host)
        guard configuration != appliedBlocking
            || vpnSkip != appliedVPNSkip
            || usesDesktopViewport != appliedDesktopViewport
            || darkMode != appliedDarkMode
            || scriptlets != appliedScriptlets
            || shield != appliedShield
            || userScriptKey != appliedUserScripts else { return }
        appliedBlocking = configuration
        appliedDesktopViewport = usesDesktopViewport
        appliedDarkMode = darkMode
        appliedScriptlets = scriptlets
        appliedShield = shield
        appliedVPNSkip = vpnSkip
        appliedUserScripts = userScriptKey
        blocker.apply(configuration, to: controller)
        // `apply` clears every user script, this one included.
        // First, so the page's own scripts and the others find it in place.
        FingerprintShield.addScript(to: controller, isPrivate: isPrivate, settings: shield)
        BrowserGeolocation.addScript(to: controller)
        BrowserPageShow.addScript(to: controller)
        LinkTaps.addScript(to: controller)
        YouTubeFullscreen.addScript(to: controller)
        BackFlash.addScript(to: controller)
        BackgroundPlayback.addScript(to: controller)
        PageMedia.addScript(to: controller)
        if vpnSkip { VPNSkipHosts.addScript(to: controller) }
        Self.addCredentialScripts(to: controller)
        controller.addUserScript(WKUserScript(
            source: BlockedResourceReport.script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: BlockedResourceReport.world
        ))
        if usesDesktopViewport {
            controller.addUserScript(WKUserScript(
                source: DesktopViewportScript.source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            ))
        }
        if darkMode {
            WebsiteDarkMode.addScript(to: controller)
        }
        if cosmeticFilteringApplies {
            CosmeticFilter.addScript(to: controller)
            BuiltInScriptlets.addScript(to: controller)
        }
        if let scriptlets {
            // In the page's own world, before any of its scripts run.
            controller.addUserScript(WKUserScript(
                source: scriptlets,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            ))
        }
        // The reader's own scripts last, after the blockers have set up.
        UserScriptInjection.add(userScripts, store: userScriptStore, to: controller, model: self, bridges: &userScriptBridges)
        // Browser extensions' content scripts, which WebKit put there, go back on.
        blocker.finishApplying(to: controller)
    }

    /// Which userscripts a web view carries, from which store revision.
    struct UserScriptKey: Equatable {
        let ids: [UUID]
        let revision: Int
    }

    /// A tap on a `.user.js` link: the small notice names the script and
    /// its site, and offers to review it (where it runs, what it may do)
    /// before installing, or to show it as code instead.
    func offerUserScript(at url: URL) {
        Task { [weak self] in
            do {
                let draft = try await UserScriptStore.draft(from: url)
                guard let self else { return }
                let name = draft.metadata.displayName(language: AppLanguage.current)
                let site = url.host ?? url.absoluteString
                let installed = UserScriptStore.shared.replaced(by: draft)
                let question: String
                if let installed, installed.isSameScript(as: draft.metadata, from: url) {
                    question = draft.metadata.version == installed.metadata.version
                        ? String(localized: "Reinstall \u{201C}\(name)\u{201D}?")
                        : String(localized: "Update \u{201C}\(name)\u{201D} to \(draft.metadata.version ?? "")?")
                } else {
                    question = String(localized: "Install the userscript \u{201C}\(name)\u{201D} from \(site)?")
                }
                self.showNotice(
                    question,
                    symbol: "curlybraces",
                    actionTitle: String(localized: "Review"),
                    action: { [weak self] in self?.userScriptReview = draft },
                    secondTitle: String(localized: "Show code"),
                    secondAction: { [weak self] in
                        self?.userScriptShownAsCode = url
                        self?.load(url: url)
                    }
                )
            } catch {
                self?.showNotice(error.localizedDescription, symbol: "curlybraces")
            }
        }
    }

    /// The review sheet's Install button.
    func installReviewedUserScript(_ draft: UserScriptDraft) {
        userScriptReview = nil
        Task { [weak self] in
            do {
                let script = try await UserScriptStore.shared.install(draft)
                let name = script.metadata.displayName(language: AppLanguage.current)
                self?.showNotice(
                    String(localized: "\u{201C}\(name)\u{201D} installed. It runs from the next page load."),
                    symbol: "checkmark.circle",
                    actionTitle: String(localized: "Reload"),
                    action: { [weak self] in self?.reloadForBlocking() }
                )
            } catch {
                self?.showNotice(error.localizedDescription, symbol: "curlybraces")
            }
        }
    }

    /// Passkeys (when on) and autofill. The passkey script only goes on
    /// while passkeys are on, so turning them off leaves sites to WebKit.
    static func addCredentialScripts(to controller: WKUserContentController) {
        if CredentialSettings.shared.passkeysEnabled {
            PasskeyBridge.addScript(to: controller)
        }
        AutofillBridge.addScript(to: controller)
    }

    /// Ad boxes are hidden where ads are blocked: the Ads switch is on for
    /// the site, and the page isn't shown as the original.
    var cosmeticFilteringApplies: Bool { adBlockingApplies }

    /// The Ads switch is on for this page's site (and the page isn't shown
    /// without blocking). Cosmetic filtering, scriptlets and the tap-less
    /// popup and redirect blocker all follow it.
    var adBlockingApplies: Bool {
        originalPage == nil && blocker.settings.isOn(.ads, host: blockingHost)
    }

    // MARK: - Dark mode for websites

    /// Whether this page has the dark look: on, and not turned off for its site.
    var websiteDarkModeApplies: Bool { WebsiteDarkMode.applies(to: blockingHost) }

    /// The switch changed: the page on screen follows at once, without a
    /// reload, and its next pages get the script from the start.
    func applyWebsiteDarkMode() {
        guard let webView else { return }
        let host = currentURL?.host
        applyBlocking(host: host)
        if WebsiteDarkMode.applies(to: host), let source = WebsiteDarkMode.enableScript {
            webView.evaluateJavaScript(source, in: nil, in: WebsiteDarkMode.world, completionHandler: nil)
        } else {
            webView.evaluateJavaScript(WebsiteDarkMode.disableScript, in: nil, in: WebsiteDarkMode.world, completionHandler: nil)
        }
        darkModeGeneration += 1
    }

    /// Per document. A page reports at most 2,000 addresses; this also bounds
    /// the work if something reports more.
    private static let maxCheckedResources = 5_000

    private static func withoutFragment(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    /// Keeps the address bar on the failed address while the panel shows,
    /// and back on the live page once it's gone.
    func pageErrorDidChange(isAddressFocused: Bool) {
        guard !isAddressFocused, let url = failedURL ?? currentURL else { return }
        addressText = BrowserInput.displayText(for: url)
    }

    func retryFailedLoad() {
        if pageError == .crashed {
            reviveAfterCrash()
            return
        }
        guard let failedURL else {
            webView?.reload()
            return
        }
        load(url: failedURL)
    }

    /// The page's process was ended (usually for memory). Asking the same web
    /// view to load again often does nothing: it stays tied to the ended
    /// process. A new web view gets a new one, as after a relaunch, and picks
    /// up the page's history, so Back still works.
    private func reviveAfterCrash() {
        let history = sleep()
        pageError = nil
        failedURL = nil
        wake(history: history)
    }

    /// Searches for the host that couldn't be found, usually a typo.
    func searchFailedHost() {
        guard let failedURL,
              let url = searchEngine.current.searchURL(for: failedURL.host ?? failedURL.absoluteString)
        else { return }
        load(url: url)
    }

    /// "Go back" on the panel. Returns true when the browser should close.
    func leaveErrorPage() -> Bool {
        let exit = BrowserPageError.exit(
            currentURL: webView?.url,
            failedURL: failedURL,
            canGoBack: webView?.canGoBack ?? false
        )
        switch exit {
        case .reveal:
            pageDidCommit()
        case .goBack:
            goBack()
        case .dismiss:
            return true
        }
        return false
    }

    func present(_ kind: BrowserDialog.Kind) {
        dialogs.append(BrowserDialog(kind: kind))
    }

    func dismissDialog(_ dialog: BrowserDialog) {
        dialogs.removeAll { $0.id == dialog.id }
    }

    /// Runs a site's request through the remembered answer or the browser's
    /// question. [completion] hears true only for an allowed site whose kinds
    /// the system has not refused; the system's own dialog comes after that.
    func requestPermission(_ kinds: [SitePermission], host: String, completion: @escaping (Bool) -> Void) {
        let store = sitePermissions
        switch store.decision(for: kinds, host: host) {
        case .grant:
            completion(allowedBySystem(kinds, host: host))
        case .deny:
            completion(false)
        case .ask:
            let answer = DialogAnswer<Bool?>(fallback: nil) { [weak self] allowed in
                guard let allowed else {
                    // Nobody answered: the site hears no for the rest of this run.
                    store.markUnanswered(for: kinds, host: host)
                    completion(false)
                    return
                }
                store.set(allowed ? .allow : .block, for: kinds, host: host)
                completion(allowed && (self?.allowedBySystem(kinds, host: host) ?? false))
            }
            present(.permission(host: host, kinds: kinds, answer))
        }
    }

    /// True while the system may still say yes. When it already said no it
    /// shows nothing more, so the browser explains where to change that.
    private func allowedBySystem(_ kinds: [SitePermission], host: String) -> Bool {
        let off = kinds.filter { kind in
            switch kind {
            case .camera: Self.isCaptureOff(.video)
            case .microphone: Self.isCaptureOff(.audio)
            case .location: BrowserLocation.shared.isOffForApp
            }
        }
        guard !off.isEmpty else { return true }
        // Explained once per site per run: asking again just hears the refusal.
        if sitePermissions.shouldExplainSystemAccess(host: host) {
            present(.systemAccessOff(kinds: off))
        }
        return false
    }

    private static func isCaptureOff(_ media: AVMediaType) -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .denied, .restricted: true
        default: false
        }
    }

    /// The site on screen and its subdomains, as "Forget this site" sees it.
    var forgettableSite: String? { BrowsingData.site(of: blockingHost) }

    /// Asks with a notice, then removes everything the browser keeps of the
    /// site on screen (see `BrowsingData.forget`) and reloads the page, now
    /// signed out.
    func offerToForgetSite() {
        guard let site = forgettableSite else { return }
        showNotice(
            String(localized: "Remove everything \(site) stored?"),
            symbol: "trash",
            actionTitle: String(localized: "Forget")
        ) { [weak self] in
            guard let self, let store = webView?.configuration.websiteDataStore else { return }
            Task { @MainActor in
                await BrowsingData.forget(site: site, in: store)
                self.webView?.reload()
                self.showNotice(String(localized: "Forgot \(site)"), symbol: "checkmark")
            }
        }
    }

    /// Bottom toast for the browser itself, same language as the pin notice.
    /// While a question is up it waits its turn, so it never pushes one out.
    func showNotice(_ text: String, symbol: String = "exclamationmark.circle") {
        if isAsking {
            enqueue(QueuedNotice(text: text, symbol: symbol))
            return
        }
        showPinNotice(text, symbol: symbol)
    }

    /// A notice with a button: it stays a little longer, to give time to tap.
    /// [onIgnore] runs when it fades or another notice replaces it untapped.
    func showNotice(
        _ text: String,
        symbol: String,
        actionTitle: String,
        action: @escaping () -> Void,
        secondTitle: String? = nil,
        secondAction: (() -> Void)? = nil,
        onIgnore: (() -> Void)? = nil
    ) {
        // A question already up keeps its place: this one comes after it.
        if isAsking {
            enqueue(QueuedNotice(
                text: text, symbol: symbol, actionTitle: actionTitle, action: action,
                secondTitle: secondTitle, secondAction: secondAction, onIgnore: onIgnore
            ))
            return
        }
        showPinNotice(text, symbol: symbol, duration: secondTitle == nil ? 6.0 : 8.0)
        noticeActionTitle = actionTitle
        noticeAction = action
        noticeSecondTitle = secondAction == nil ? nil : secondTitle
        noticeSecondAction = secondAction
        noticeIgnore = onIgnore
    }

    /// A notice waiting for the question on screen to be answered or fade.
    private struct QueuedNotice {
        let text: String
        let symbol: String
        var actionTitle: String?
        var action: (() -> Void)?
        var secondTitle: String?
        var secondAction: (() -> Void)?
        var onIgnore: (() -> Void)?
    }

    @ObservationIgnored private var noticeQueue: [QueuedNotice] = []

    /// A notice with a button is on screen.
    private var isAsking: Bool { pinNotice != nil && noticeAction != nil }

    private func enqueue(_ notice: QueuedNotice) {
        noticeQueue.append(notice)
        // Only the latest few: older ones are stale by the time they'd show.
        while noticeQueue.count > 3 {
            noticeQueue.removeFirst().onIgnore?()
        }
    }

    /// The next waiting notice, if any.
    private func showQueuedNotice() {
        guard !isAsking, !noticeQueue.isEmpty else { return }
        let next = noticeQueue.removeFirst()
        if let title = next.actionTitle, let action = next.action {
            showNotice(
                next.text, symbol: next.symbol, actionTitle: title, action: action,
                secondTitle: next.secondTitle, secondAction: next.secondAction, onIgnore: next.onIgnore
            )
        } else {
            showNotice(next.text, symbol: next.symbol)
        }
    }

    /// The notice's button, if it has one.
    private(set) var noticeActionTitle: String?
    /// A second button, before the first, for the other answer.
    private(set) var noticeSecondTitle: String?
    @ObservationIgnored private var noticeAction: (() -> Void)?
    @ObservationIgnored private var noticeSecondAction: (() -> Void)?
    @ObservationIgnored private var noticeIgnore: (() -> Void)?

    func runNoticeAction(second: Bool = false) {
        let action = second ? noticeSecondAction : noticeAction
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            pinNotice = nil
            noticeActionTitle = nil
            noticeSecondTitle = nil
        }
        noticeAction = nil
        noticeSecondAction = nil
        noticeIgnore = nil
        action?()
        // The answer's own confirmation shows for a moment, then the next
        // waiting question.
        if !noticeQueue.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1_400))
                self?.showQueuedNotice()
            }
        }
    }

    /// The notice's question went unanswered.
    private func noticeWasIgnored() {
        let ignored = noticeIgnore
        noticeIgnore = nil
        ignored?()
    }

    private func showPinNotice(_ text: String, symbol: String = "pin.slash.fill", duration: TimeInterval = 4.0) {
        noticeWasIgnored()
        noticeActionTitle = nil
        noticeAction = nil
        noticeSecondTitle = nil
        noticeSecondAction = nil
        pinNotice = text
        pinNoticeSymbol = symbol
        pinNoticeDismissTask?.cancel()
        // A long notice stays long enough to read: about 15 letters a second.
        let duration = max(duration, Double(text.count) / 15)
        pinNoticeDismissTask = Task {
            let nanoseconds = UInt64(duration * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                pinNotice = nil
            }
            noticeWasIgnored()
            noticeAction = nil
            showQueuedNotice()
        }
    }

    /// Runs one script in the page, or nil when it does not answer within
    /// `limit`. A web content process that died or a page that slept never
    /// calls back, and the caller must not wait on it.
    private func pageScriptAnswer(_ script: String, within limit: Duration) async -> String? {
        guard let webView else { return nil }
        let answer = ScriptAnswer()
        return await withCheckedContinuation { continuation in
            answer.wait(continuation)
            webView.evaluateJavaScript(script) { result, _ in
                let value = result as? String
                Task { @MainActor in answer.finish(value) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                answer.finish(nil)
            }
        }
    }

    // MARK: - Theme color

    /// The page's colour, as the top area and the bar use it. The
    /// pull-to-refresh spinner follows it as well: it has to contrast with the
    /// page behind it, not with the app's own theme.
    func setThemeColor(_ color: Color?) {
        // Read again on every scroll pause: an unchanged colour must not
        // restart the bar's colour animation.
        guard themeColor != color else { return }
        themeColor = color
        updateRefreshTint()
    }

    private func updateRefreshTint() {
        (webView as? MiniBrowserWebView)?.refreshControl?.tintColor = MiniBrowserRefresh.spinnerTint(
            pageIsDark: themeColor.map(\.isDarkBackground)
        )
    }

    /// The page's colour from its own answer, or none when the answer is not
    /// a colour this app reads.
    func updateThemeColor(from string: String?) {
        setThemeColor(Self.parsedThemeColor(string))
    }

    func updateSideColor(from string: String?) {
        let color = Self.parsedThemeColor(string).map { UIColor($0) }
        guard sideColor != color else { return }
        sideColor = color
    }

    /// A colour named in the page's answer, or nil for one it does not name in
    /// a form this app reads.
    private static func parsedThemeColor(_ string: String?) -> Color? {
        guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else {
            return nil
        }
        if string.starts(with: "#") {
            return Color(hex: string)
        }
        if string.starts(with: "rgb") {
            return Color(cssRGB: string)
        }
        return nil
    }
}

/// Settles one script answer. The page's answer and the waiting limit can both
/// arrive, and a continuation may only be resumed once, so the first one wins.
private final class ScriptAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?
    private var finished = false

    /// Takes the lookup's continuation. A lookup already settled resumes it
    /// with no answer.
    func wait(_ continuation: CheckedContinuation<String?, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// The page's answer, or nil for the limit. Later answers are dropped.
    func finish(_ answer: String?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: answer)
    }
}

/// Loads one suggest response. Failures throw; the model turns them into an empty list.
protocol SearchSuggestionFetching: Sendable {
    func fetch(_ url: URL) async throws -> Data
}

/// Ephemeral session: suggest requests do not send or store browser cookies,
/// and go through the browser VPN while it's on (`suggestionSession`).
struct LiveSearchSuggestionClient: SearchSuggestionFetching {
    /// A suggest answer is a short list; anything far bigger is not one.
    static let maxBodySize = 64 * 1024

    func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        request.setValue("application/json, text/javascript, */*", forHTTPHeaderField: "Accept")
        guard let session = await BrowserVPN.shared.suggestionSession() else {
            throw URLError(.notConnectedToInternet)
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        // The limit is enforced while the answer arrives, so a huge body is
        // never held in memory: a known length is refused before the first byte.
        guard http.expectedContentLength <= Int64(Self.maxBodySize) else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data(capacity: Self.maxBodySize)
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= Self.maxBodySize else {
                throw URLError(.dataLengthExceedsMaximum)
            }
        }
        return data
    }
}

