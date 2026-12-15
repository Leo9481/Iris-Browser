import QuartzCore
import XCTest
@testable import ZenCompanion

/// Popups and redirects a page makes on its own, and the sign-in pages
/// that go through: known by their host, never by their address's query.
final class PopupBlockingTests: XCTestCase {
    private let site = URL(string: "https://www.shop.example/login")!

    /// A redirect long after the page loaded and the last tap.
    private func blocksRedirect(from page: URL, to target: URL, returning: Bool = false, inWindow: Bool = false) -> Bool {
        let now = CACurrentMediaTime()
        return PopupBlocking.blocksRedirect(
            from: page,
            to: target,
            returning: returning,
            inWindow: inWindow,
            navigationInFlight: false,
            pageFinishedAt: now - 60,
            lastTouchAt: now - 30,
            appLoadAt: now - 120
        )
    }

    func testSignInHostsAreKnownByHostAlone() {
        for address in [
            "https://accounts.google.com/o/oauth2/v2/auth",
            "https://accounts.youtube.com/accounts/SetSID",
            "https://appleid.apple.com/auth/authorize",
            "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
        ] {
            XCTAssertTrue(PopupBlocking.isSignInPage(URL(string: address)!), address)
        }
    }

    func testLookalikesAndQueriesAreNotSignInPages() {
        for address in [
            // Any page can put these in its own address.
            "https://promo.ads.example/go?client_id=1&redirect_uri=https://x.example&code=1&state=2",
            "https://accounts.google.com.evil.example/",
            "https://accounts.google.evil-site.com/",
            "https://accounts.google.co.uk.evil.example/",
            "https://accounts.google.evil.com/",
            "https://myaccounts.google.com.example/",
            "https://evil.auth0.com/authorize",
            "https://www.google.com/",
            // Not over HTTPS.
            "http://accounts.google.com/",
        ] {
            XCTAssertFalse(PopupBlocking.isSignInPage(URL(string: address)!), address)
        }
    }

    func testAnUnsizedSignInPopupOpens() {
        let google = URL(string: "https://accounts.google.com/o/oauth2/v2/auth?client_id=1")!
        XCTAssertFalse(PopupBlocking.blocksPopup(linkTapped: false, from: site, to: google, sized: false))
    }

    func testAnUnsizedAdPopupIsStillBlocked() {
        let ad = URL(string: "https://promo.ads.example/offer?client_id=1&redirect_uri=x&code=1&state=2")!
        XCTAssertTrue(PopupBlocking.blocksPopup(linkTapped: false, from: site, to: ad, sized: false))
    }

    /// A sign-in popup is never touched before it moves to the sign-in, and
    /// the way back comes after Face ID or a passkey, long after a tap.
    func testRedirectsToAndFromSignInGoThrough() {
        let handler = URL(string: "https://shop-app.firebaseapp.com/__/auth/handler")!
        let google = URL(string: "https://accounts.google.com/signin/v2/challenge/pk")!
        XCTAssertFalse(blocksRedirect(from: handler, to: google))
        XCTAssertFalse(blocksRedirect(from: google, to: handler))
        XCTAssertFalse(blocksRedirect(from: google, to: site))
    }

    /// Any sign-in service, known or not: the way back goes to the site the
    /// tab came from, and a sign-in window moves between sites by itself.
    func testAnySignInReturningOrInAWindowGoesThrough() {
        let provider = URL(string: "https://id.small-provider.example/approve")!
        XCTAssertTrue(blocksRedirect(from: provider, to: site))
        XCTAssertFalse(blocksRedirect(from: provider, to: site, returning: true))
        XCTAssertFalse(blocksRedirect(from: provider, to: site, inWindow: true))
        XCTAssertFalse(blocksRedirect(from: site, to: provider, inWindow: true))
    }

    func testOtherRedirectsWithoutATapAreStillBlocked() {
        let spam = URL(string: "https://win.spam.example/?code=1&state=2")!
        XCTAssertTrue(blocksRedirect(from: site, to: spam))
        // A page whose own address looks like a sign-in's gets nothing extra.
        let fakeCallback = URL(string: "https://www.shop.example/cb?code=1&state=2")!
        XCTAssertTrue(blocksRedirect(from: fakeCallback, to: spam))
    }

    // MARK: - Real taps on links

    func testAWindowCountsAsATappedLinkOnlyForTheLinkTapped() {
        let now = CACurrentMediaTime()
        let link = URL(string: "https://news.example/story?id=4#top")!
        let taps = [(url: link, at: now - 0.2)]
        // The same address, its # part aside, and any case in the host.
        XCTAssertTrue(LinkTaps.isTappedLink(URL(string: "https://NEWS.example/story?id=4")!, taps: taps, now: now))
        // An ad's window that rides on the same tap.
        XCTAssertFalse(LinkTaps.isTappedLink(URL(string: "https://ad.example/")!, taps: taps, now: now))
        XCTAssertFalse(LinkTaps.isTappedLink(URL(string: "https://news.example/story?id=5")!, taps: taps, now: now))
        XCTAssertFalse(LinkTaps.isTappedLink(URL(string: "http://news.example/story?id=4")!, taps: taps, now: now))
        // Too long ago, or no tap at all.
        XCTAssertFalse(LinkTaps.isTappedLink(link, taps: [(url: link, at: now - 5)], now: now))
        XCTAssertFalse(LinkTaps.isTappedLink(link, taps: [], now: now))
    }

    func testALinkThePageRewritesAsItIsTappedStillCounts() {
        let now = CACurrentMediaTime()
        let shop = URL(string: "https://shop.example/item")!
        let counted = URL(string: "https://redirect.example/out?u=shop")!
        let taps = [(url: shop, at: now - 0.1), (url: counted, at: now - 0.1)]
        XCTAssertTrue(LinkTaps.isTappedLink(counted, taps: taps, now: now))
        XCTAssertTrue(LinkTaps.isTappedLink(shop, taps: taps, now: now))
    }

    func testAScriptsWindowToAnotherSiteIsBlockedEvenWithATap() {
        // WebKit calls a link a script clicks "activated"; without a real tap
        // on that link it is a script's window.
        let ad = URL(string: "https://track.ads.example/click")!
        let tapped = LinkTaps.isTappedLink(ad, taps: [(url: URL(string: "https://www.shop.example/next")!, at: CACurrentMediaTime())])
        XCTAssertFalse(tapped)
        XCTAssertTrue(PopupBlocking.blocksPopup(linkTapped: tapped, from: site, to: ad, sized: false))
        XCTAssertFalse(PopupBlocking.blocksPopup(linkTapped: true, from: site, to: ad, sized: false))
    }

    func testOnlyAWindowSizedLikeASignInCountsAsSized() {
        let phone = CGSize(width: 393, height: 852)
        // Sign-in and payment windows ask for a window of their own size.
        XCTAssertTrue(PopupBlocking.isSignInSize(width: 500, height: 600, screen: phone))
        XCTAssertTrue(PopupBlocking.isSignInSize(width: 450, height: nil, screen: phone))
        // No size, a popunder's speck, the whole screen, a made-up size.
        XCTAssertFalse(PopupBlocking.isSignInSize(width: nil, height: nil, screen: phone))
        XCTAssertFalse(PopupBlocking.isSignInSize(width: 5, height: 5, screen: phone))
        XCTAssertFalse(PopupBlocking.isSignInSize(width: 393, height: 852, screen: phone))
        XCTAssertFalse(PopupBlocking.isSignInSize(width: 99999, height: 99999, screen: phone))
    }

    func testAMoveRightAfterAScriptsWindowIsBlockedEvenWithATap() {
        let now = CACurrentMediaTime()
        let ad = URL(string: "https://ads.example.net/landing")!
        func blocks(afterScriptWindow: Bool) -> Bool {
            PopupBlocking.blocksRedirect(
                from: site, to: ad, returning: false, inWindow: false,
                navigationInFlight: false, pageFinishedAt: now - 60,
                lastTouchAt: now - 0.5, appLoadAt: now - 120,
                afterScriptWindow: afterScriptWindow
            )
        }
        XCTAssertFalse(blocks(afterScriptWindow: false))
        XCTAssertTrue(blocks(afterScriptWindow: true))
    }
}
