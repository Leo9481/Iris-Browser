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
}
