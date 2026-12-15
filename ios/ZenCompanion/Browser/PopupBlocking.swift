import Foundation
import QuartzCore
import WebKit

/// Popups and redirects a page makes on its own, without a tap: a page can
/// still open windows and send you elsewhere when you ask it to.
///
/// WebKit already refuses `window.open` without any touch. What gets through
/// is a script that rides on a tap to open another site, and a page that
/// sends you to another site later, with no tap at all. Both are stopped
/// here, each with a notice that can open the address anyway.
enum PopupBlocking {
    /// A touch this recent is what the page is answering. Generous: a
    /// sign-in button may wait on the network before it redirects.
    static let touchWindow: CFTimeInterval = 5
    /// A page just loaded may still be finishing its own redirect (a link
    /// shortener, a sign-in hand-off).
    static let settleTime: CFTimeInterval = 3
    /// After a page opens a script's window, its own move to another site
    /// this soon is the other half of a tab-under: the page reopened in a
    /// new tab, and this one sent to an ad.
    static let tabUnderTime: CFTimeInterval = 5

    /// A window sized like a sign-in or payment window: a size asked for,
    /// neither a speck (popunders open 5 by 5 windows) nor the whole screen
    /// ([screen] wide, or a made-up 99999). Ads ask for both to pass as one.
    static func isSignInSize(width: Double?, height: Double?, screen: CGSize) -> Bool {
        guard width != nil || height != nil else { return false }
        if let width, width < 100 || width > 4000 { return false }
        if let height, height < 100 || height > 4000 { return false }
        if let width, abs(width - screen.width) <= 2, (height ?? screen.height) >= screen.height * 0.7 { return false }
        return true
    }

    /// A new window from a script, to another site, that isn't sized like a
    /// sign-in or payment window. A tapped `target=_blank` link, a window on
    /// the page's own site, a sized window and a blank window all open.
    /// A window to a sign-in page opens too, sized or not.
    static func blocksPopup(linkTapped: Bool, from page: URL?, to target: URL, sized: Bool) -> Bool {
        guard !linkTapped, !sized, !isSignInPage(target),
              let targetHost = target.host, !targetHost.isEmpty,
              let pageHost = page?.host, !pageHost.isEmpty
        else { return false }
        return !BlockList.isSameSite(pageHost, targetHost)
    }

    /// A page that, once loaded and with no touch, sends the tab to another
    /// site. Loading, the app's own loads, a recent touch and the same site
    /// all go through. So do the moves of a sign-in, whoever runs it, which
    /// can come long after the last tap (Face ID, a passkey, a code from
    /// another device):
    /// - `returning`: back to a site this tab already showed, as a sign-in
    ///   returns to the site that sent you to it. Not an ad's way in: an
    ///   ad's site isn't one you were on.
    /// - `inWindow`: inside a window a page opened (a sign-in or payment
    ///   window, never touched before it moves on). Ads that open windows
    ///   are refused when the window opens, or as its first page loads.
    /// - to or from a known sign-in page.
    static func blocksRedirect(
        from page: URL?,
        to target: URL,
        returning: Bool = false,
        inWindow: Bool = false,
        navigationInFlight: Bool,
        pageFinishedAt: CFTimeInterval,
        lastTouchAt: CFTimeInterval,
        appLoadAt: CFTimeInterval,
        afterScriptWindow: Bool = false
    ) -> Bool {
        let now = CACurrentMediaTime()
        // Just after the page opened a script's window, a tap or a page still
        // settling doesn't excuse the move: that is how a tab-under works.
        let excused = !afterScriptWindow && (
            pageFinishedAt <= 0 || now - pageFinishedAt <= settleTime
                || now - lastTouchAt <= touchWindow
                || now - appLoadAt <= touchWindow
        )
        guard !navigationInFlight, !returning, !inWindow, !excused,
              !isSignInPage(target), !(page.map(isSignInPage) ?? false),
              let targetHost = target.host, !targetHost.isEmpty,
              let pageHost = page?.host, !pageHost.isEmpty
        else { return false }
        return !BlockList.isSameSite(pageHost, targetHost)
    }

    /// A page of a sign-in service that sends people back to the site that
    /// asked. Known by its host alone, never by its address's query: any
    /// page can put `client_id` or `code` in its own links. Only hosts that
    /// serve nothing but sign-in, so no one can put an ad or a page of
    /// their own there.
    static func isSignInPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty
        else { return false }
        // Exact names only: a pattern (accounts.google.*) would also match
        // a name someone else owns.
        return signInHosts.contains(host)
    }

    private static let signInHosts: Set<String> = [
        // Google, and the YouTube stop it makes to sign you in there too.
        "accounts.google.com", "accounts.youtube.com",
        "appleid.apple.com", "idmsa.apple.com",
        "login.microsoftonline.com", "login.microsoft.com", "login.live.com",
    ]
}

/// The links the reader really taps. WebKit calls a link "activated" when
/// a script clicks it during a tap too, which is how many ads open their
/// windows (a link made on the spot, or one hidden over the player). A
/// window counts as a tapped link only when the page saw a real tap on a
/// link to that very address, one that can be seen.
enum LinkTaps {
    static let handlerName = "zenLinkTap"
    /// A tap this recent is the one that opened the window.
    static let tapWindow: CFTimeInterval = 1.5

    @MainActor static var world: WKContentWorld { .world(name: "ZenLinkTaps") }

    /// How many of the last taps are kept: a page can change a link's
    /// address as it's tapped, and both addresses count.
    static let kept = 4

    /// Whether a window for [url] comes from one of [taps], the reader's
    /// last taps on links: the same address (its `#` part aside), just now.
    static func isTappedLink(
        _ url: URL,
        taps: [(url: URL, at: CFTimeInterval)],
        now: CFTimeInterval = CACurrentMediaTime()
    ) -> Bool {
        taps.contains { tap in
            now >= tap.at && now - tap.at < tapWindow && sameAddress(url, tap.url)
        }
    }

    static func sameAddress(_ a: URL, _ b: URL) -> Bool {
        func parts(_ url: URL) -> [String]? {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = components.scheme?.lowercased(),
                  let host = components.host?.lowercased() else { return nil }
            let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
            return [scheme, host, String(components.port ?? -1), path, components.percentEncodedQuery ?? ""]
        }
        guard let left = parts(a), let right = parts(b) else { return false }
        return left == right
    }

    @MainActor static func addScript(to controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: world
        ))
    }

    /// Reports a real tap (never a script's click) on a link that shows:
    /// not see-through, not hidden, and with something in it to tap, text,
    /// a picture or a background, not an empty box laid over the page.
    static let script = """
    (function () {
      if (window.__zenLinkTaps) return;
      window.__zenLinkTaps = true;
      var shows = function (link) {
        var opacity = 1;
        for (var node = link; node && node.nodeType === 1; node = node.parentElement || (node.getRootNode && node.getRootNode().host)) {
          var style = getComputedStyle(node);
          if (style.visibility === 'hidden' || style.display === 'none') return false;
          opacity *= parseFloat(style.opacity);
          if (!(opacity >= 0.1)) return false;
        }
        if ((link.textContent || '').trim()) return true;
        if (link.querySelector('img, svg, picture, video, canvas, input, button')) return true;
        var own = getComputedStyle(link);
        if (own.backgroundImage && own.backgroundImage !== 'none') return true;
        var colour = /rgba?\\(([^)]*)\\)/.exec(own.backgroundColor || '');
        if (colour) {
          var alpha = colour[1].split(',')[3];
          if (alpha === undefined || parseFloat(alpha) > 0.1) return true;
        }
        return false;
      };
      var tell = function (href) {
        try { window.webkit.messageHandlers.\(handlerName).postMessage(String(href)); } catch (e) {}
      };
      // The link under an event: the whole path, since a link inside a web
      // component's shadow tree shows up at the document as the component.
      var linkOf = function (event) {
        var path = event.composedPath ? event.composedPath() : [event.target];
        for (var i = 0; i < path.length; i++) {
          var node = path[i];
          if (node && (node.tagName === 'A' || node.tagName === 'AREA') && node.hasAttribute('href')) return node;
        }
        return null;
      };
      var opensWindow = function (target) {
        return !!target && !/^_(self|parent|top)$/i.test(target);
      };
      // The link as it was when the finger came down, before the page's
      // own handlers could touch it: an ad turns the tapped link into one
      // to the ad, in a new tab, and sends this tab on to the link itself.
      var touched = null;
      window.addEventListener('pointerdown', function (event) {
        touched = null;
        try {
          if (!event.isTrusted) return;
          var link = linkOf(event);
          if (link) touched = { link: link, href: String(link.href), target: link.target || '' };
        } catch (e) {}
      }, true);
      var tapped = null;
      document.addEventListener('click', function (event) {
        tapped = null;
        try {
          if (!event.isTrusted) return;
          var link = linkOf(event);
          if (!link || (link.tagName === 'A' && !shows(link))) return;
          var first = touched && touched.link === link ? touched : { link: link, href: String(link.href), target: link.target || '' };
          tell(first.href);
          // A link that opened a new tab to begin with may get another
          // address as it's tapped (a redirect that counts the click): it
          // counts too, once the page's handlers have run.
          if (opensWindow(first.target)) {
            tapped = first;
            if (String(link.href) !== first.href && opensWindow(link.target)) tell(link.href);
          }
        } catch (e) {}
      }, true);
      window.addEventListener('click', function (event) {
        try {
          if (tapped && event.isTrusted && opensWindow(tapped.link.target) && String(tapped.link.href) !== tapped.href) {
            tell(tapped.link.href);
          }
        } catch (e) {}
        tapped = null;
        touched = null;
      }, false);
    })();
    """

    /// Weak to the model, which owns the web view holding this handler.
    final class Handler: NSObject, WKScriptMessageHandler {
        private weak var model: MiniBrowserModel?

        init(model: MiniBrowserModel) {
            self.model = model
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let text = message.body as? String, text.count < 4096, let url = URL(string: text) else { return }
            MainActor.assumeIsolated {
                guard let model else { return }
                model.linkTaps.append((url, CACurrentMediaTime()))
                if model.linkTaps.count > LinkTaps.kept { model.linkTaps.removeFirst(model.linkTaps.count - LinkTaps.kept) }
            }
        }
    }
}
