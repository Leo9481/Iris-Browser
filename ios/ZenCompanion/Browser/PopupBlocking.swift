import Foundation
import QuartzCore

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
        appLoadAt: CFTimeInterval
    ) -> Bool {
        let now = CACurrentMediaTime()
        guard !navigationInFlight, !returning, !inWindow,
              pageFinishedAt > 0, now - pageFinishedAt > settleTime,
              now - lastTouchAt > touchWindow,
              now - appLoadAt > touchWindow,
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
