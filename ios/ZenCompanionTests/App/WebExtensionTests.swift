import XCTest
@testable import ZenCompanion

final class WebExtensionTests: XCTestCase {
    /// Full uBlock Origin (Manifest V2): it holds requests to block them,
    /// which WebKit can't do.
    func testABlockingRequestExtensionIsWarnedAbout() {
        let manifest: [String: Any] = [
            "manifest_version": 2,
            "permissions": ["webRequest", "webRequestBlocking", "storage", "<all_urls>", "http://*/*"],
        ]
        let compatibility = ExtensionCompatibility(manifest: manifest, supported: ["webRequest", "storage"])
        XCTAssertEqual(compatibility.lines, [ExtensionCompatibility.title(for: "webRequestBlocking")])
    }

    /// Dark Reader: everything it asks for runs, so there's no warning.
    func testAnExtensionWebKitRunsIsNotWarnedAbout() {
        let manifest: [String: Any] = [
            "manifest_version": 3,
            "permissions": ["alarms", "contextMenus", "storage", "scripting"],
            "optional_permissions": ["tabs"],
            "host_permissions": ["*://*/*"],
        ]
        let compatibility = ExtensionCompatibility(
            manifest: manifest, supported: ["alarms", "contextMenus", "storage", "scripting", "tabs"]
        )
        XCTAssertTrue(compatibility.isEmpty)
    }

    /// What WebKit dropped, and browser parts it doesn't have, are named.
    func testDroppedPermissionsAndMissingPartsAreNamed() {
        let manifest: [String: Any] = [
            "permissions": ["storage", "sidePanel", "tabGroups"],
            "optional_permissions": ["downloads"],
            "side_panel": ["default_path": "panel.html"],
        ]
        let compatibility = ExtensionCompatibility(manifest: manifest, supported: ["storage"])
        XCTAssertEqual(compatibility.lines, [
            ExtensionCompatibility.title(for: "sidePanel"),
            "tabGroups",
            ExtensionCompatibility.title(for: "downloads"),
        ])
    }

    func testALongListIsShortened() {
        let names = (1...9).map { "api\($0)" }
        let compatibility = ExtensionCompatibility(manifest: ["permissions": names], supported: [])
        XCTAssertEqual(compatibility.shown(limit: 5).count, 6)
        XCTAssertEqual(compatibility.shown(limit: 5).prefix(5), names.prefix(5))
        let six = ExtensionCompatibility(manifest: ["permissions": Array(names.prefix(6))], supported: [])
        XCTAssertEqual(six.shown(limit: 5), Array(names.prefix(6)))
    }

    /// A tiny ZIP archive: an end record with nothing in it is enough for
    /// the header checks.
    private let zip = Data([0x50, 0x4B, 0x05, 0x06] + Array(repeating: 0, count: 18))

    private func le32(_ value: Int) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)]
    }

    // MARK: - .crx headers

    func testCRX3HeaderIsStripped() throws {
        let header: [UInt8] = Array(repeating: 0xAB, count: 37)
        let crx = Data(Array("Cr24".utf8) + le32(3) + le32(header.count) + header) + zip
        XCTAssertEqual(ExtensionPackage.kind(of: crx), .crx)
        XCTAssertEqual(try ExtensionPackage.zipData(fromCRX: crx), zip)
        XCTAssertEqual(try ExtensionPackage.archive(from: crx), zip)
    }

    func testCRX2HeaderIsStripped() throws {
        let key: [UInt8] = Array(repeating: 1, count: 12)
        let signature: [UInt8] = Array(repeating: 2, count: 7)
        let crx = Data(Array("Cr24".utf8) + le32(2) + le32(key.count) + le32(signature.count) + key + signature) + zip
        XCTAssertEqual(try ExtensionPackage.zipData(fromCRX: crx), zip)
    }

    func testZipPassesThrough() throws {
        let local = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00])
        XCTAssertEqual(ExtensionPackage.kind(of: local), .zip)
        XCTAssertEqual(try ExtensionPackage.archive(from: local), local)
    }

    func testHeaderPointingPastTheEndIsDamaged() {
        let crx = Data(Array("Cr24".utf8) + le32(3) + le32(10_000)) + zip
        XCTAssertThrowsError(try ExtensionPackage.zipData(fromCRX: crx)) { error in
            XCTAssertEqual(error as? ExtensionPackage.Failure, .damagedCRX)
        }
    }

    func testHeaderNotFollowedByZipIsDamaged() {
        let crx = Data(Array("Cr24".utf8) + le32(3) + le32(4) + [0, 0, 0, 0]) + Data("not a zip".utf8)
        XCTAssertThrowsError(try ExtensionPackage.zipData(fromCRX: crx))
    }

    func testUnknownVersionAndShortFilesAreDamaged() {
        XCTAssertThrowsError(try ExtensionPackage.zipData(fromCRX: Data(Array("Cr24".utf8) + le32(9) + le32(0)) + zip))
        XCTAssertThrowsError(try ExtensionPackage.zipData(fromCRX: Data("Cr24".utf8)))
        XCTAssertThrowsError(try ExtensionPackage.zipData(fromCRX: Data(Array("Cr24".utf8) + le32(2) + le32(0))))
    }

    func testOtherFilesAreNotExtensions() {
        XCTAssertNil(ExtensionPackage.kind(of: Data("<html>".utf8)))
        XCTAssertThrowsError(try ExtensionPackage.archive(from: Data("<html></html>".utf8))) { error in
            XCTAssertEqual(error as? ExtensionPackage.Failure, .notAnExtension)
        }
    }

    // MARK: - Permission review

    func testAllSitesCollapses() {
        for pattern in ["<all_urls>", "*://*/*", "https://*/*", "http://*/*"] {
            let review = ExtensionPermissionReview(permissions: [], matchPatterns: [pattern, "https://example.com/*"])
            XCTAssertTrue(review.allSites, pattern)
            XCTAssertEqual(review.sites, [], pattern)
        }
    }

    func testSitesAreNamedByHost() {
        let review = ExtensionPermissionReview(
            permissions: [],
            matchPatterns: ["https://*.example.com/*", "*://news.example.org/path/*", "https://*.example.com/other"]
        )
        XCTAssertFalse(review.allSites)
        XCTAssertEqual(review.sites, ["*.example.com", "news.example.org"])
    }

    func testSensitivePermissionsComeFirstAndGrantsMatchRequest() {
        let review = ExtensionPermissionReview(
            permissions: ["storage", "tabs", "alarms", "scripting", "storage"],
            matchPatterns: ["https://example.com/*"],
            optionalPermissions: ["cookies", "tabs"],
            optionalMatchPatterns: ["<all_urls>"]
        )
        XCTAssertEqual(review.permissions.map(\.id), ["scripting", "tabs", "alarms", "storage"])
        XCTAssertEqual(review.permissions.filter(\.isSensitive).map(\.id), ["scripting", "tabs"])
        // Only what it asks for up front is granted; optional ones wait.
        XCTAssertEqual(review.grantedPermissions, ["storage", "tabs", "alarms", "scripting"])
        XCTAssertEqual(review.grantedMatchPatterns, ["https://example.com/*"])
        XCTAssertEqual(review.optionalPermissions.map(\.id), ["cookies"])
        XCTAssertTrue(review.optionalAllSites)
    }

    func testUnknownPermissionKeepsItsName() {
        let review = ExtensionPermissionReview(permissions: ["somethingNew"], matchPatterns: [])
        XCTAssertEqual(review.permissions.first?.title, "somethingNew")
        XCTAssertFalse(review.permissions.first?.isSensitive ?? true)
    }

    func testNothingRequested() {
        let review = ExtensionPermissionReview(permissions: [], matchPatterns: [])
        XCTAssertTrue(review.asksForNothing)
        XCTAssertFalse(ExtensionPermissionReview(permissions: ["activeTab"], matchPatterns: []).asksForNothing)
    }

    func testUpdateListsWhatsNew() {
        let old = ExtensionPermissionReview(permissions: ["storage"], matchPatterns: ["https://a.example/*"])
        let newer = ExtensionPermissionReview(
            permissions: ["storage", "tabs"], matchPatterns: ["https://a.example/*", "https://b.example/*"]
        )
        XCTAssertEqual(old.added(in: newer), [ExtensionPermissionReview.title(for: "tabs"), "b.example"])
        let everything = ExtensionPermissionReview(permissions: ["storage"], matchPatterns: ["<all_urls>"])
        XCTAssertEqual(old.added(in: everything).count, 1)
        XCTAssertEqual(everything.added(in: newer), [ExtensionPermissionReview.title(for: "tabs")])
    }

    // MARK: - Links

    func testChromeWebStoreLinks() {
        let id = "ddkjiahejlhfcafbddmgiahcphecmpfh"
        XCTAssertEqual(
            ExtensionLink.parse("https://chromewebstore.google.com/detail/ublock-origin-lite/\(id)"),
            .chromeWebStore(id: id)
        )
        XCTAssertEqual(
            ExtensionLink.parse("https://chrome.google.com/webstore/detail/name/\(id)?hl=en"),
            .chromeWebStore(id: id)
        )
        let url = ExtensionLink.chromeWebStore(id: id).downloadURL
        XCTAssertEqual(url?.host, "clients2.google.com")
        XCTAssertTrue(url?.absoluteString.contains(id) ?? false)
        XCTAssertNil(ExtensionLink.parse("https://chromewebstore.google.com/category/extensions"))
    }

    func testFirefoxAddonsLinks() throws {
        let link = ExtensionLink.parse("https://addons.mozilla.org/it/firefox/addon/darkreader/")
        XCTAssertEqual(link, .firefoxAddons(slug: "darkreader"))
        XCTAssertEqual(link?.firefoxLookupURL?.absoluteString, "https://addons.mozilla.org/api/v5/addons/addon/darkreader/")
        let answer = Data(#"{"current_version":{"file":{"url":"https://addons.mozilla.org/files/dark.xpi"}}}"#.utf8)
        XCTAssertEqual(ExtensionLink.firefoxFileURL(inLookup: answer)?.absoluteString, "https://addons.mozilla.org/files/dark.xpi")
        XCTAssertNil(ExtensionLink.firefoxFileURL(inLookup: Data("{}".utf8)))
        let file = "https://addons.mozilla.org/firefox/downloads/file/123/x.xpi"
        XCTAssertEqual(ExtensionLink.parse(file), .direct(URL(string: file)!))
    }

    func testDirectAndRefusedLinks() {
        XCTAssertEqual(ExtensionLink.parse("example.com/ext.zip"), .direct(URL(string: "https://example.com/ext.zip")!))
        XCTAssertNil(ExtensionLink.parse("http://example.com/ext.zip"))
        XCTAssertNil(ExtensionLink.parse("not a link"))
        XCTAssertNil(ExtensionLink.parse(""))
    }

    // MARK: - Identity and backups

    func testIdentityPrefersFirefoxIDThenKeyThenStore() {
        let gecko: [String: Any] = ["browser_specific_settings": ["gecko": ["id": "addon@darkreader.org"]], "key": "abc"]
        XCTAssertEqual(WebExtensionIdentity.of(gecko, storeID: "x", name: "Dark Reader"), "gecko:addon@darkreader.org")
        XCTAssertEqual(WebExtensionIdentity.of(["key": "abc"], storeID: "x", name: "n"), "key:abc")
        XCTAssertEqual(WebExtensionIdentity.of([:], storeID: "x", name: "n"), "chrome:x")
        XCTAssertEqual(WebExtensionIdentity.of([:], storeID: nil, name: "n"), "name:n")
    }

    @MainActor
    func testBackupRoundTripComesBackOffWhenUntrusted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ext-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WebExtensionStore(directory: folder.appendingPathComponent("a"))
        let package = folder.appendingPathComponent("package.zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try zip.write(to: package)
        let id = UUID()
        let item = InstalledWebExtension(
            id: id, name: "Sample", version: "1.0", enabled: true, runsInPrivateTabs: true,
            installedAt: Date(), updatedAt: Date(), sourceURL: nil, sourceName: "sample.zip",
            packageName: "\(id.uuidString).zip", identity: "name:Sample",
            grantedPermissions: ["storage"], grantedMatchPatterns: ["<all_urls>"]
        )
        try store.add(item, package: package)
        let text = try XCTUnwrap(store.backupText())

        let restored = WebExtensionStore(directory: folder.appendingPathComponent("b"))
        restored.restore(text, trusted: false)
        let back = try XCTUnwrap(restored.item(id))
        XCTAssertFalse(back.enabled)
        XCTAssertTrue(back.runsInPrivateTabs)
        XCTAssertEqual(back.grantedPermissions, ["storage"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(restored.packageURL(of: back))), zip)
    }

    @MainActor
    func testPopupSizeDefaultsToFitAndOlderListsStillLoad() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ext-popup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WebExtensionStore(directory: folder.appendingPathComponent("store"))
        let package = folder.appendingPathComponent("package.zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try zip.write(to: package)
        let id = UUID()
        let item = InstalledWebExtension(
            id: id, name: "Sample", version: "1.0", enabled: true, runsInPrivateTabs: false,
            installedAt: Date(), updatedAt: Date(), sourceURL: nil, sourceName: "sample.zip",
            packageName: "\(id.uuidString).zip", identity: "name:Sample",
            grantedPermissions: [], grantedMatchPatterns: []
        )
        try store.add(item, package: package)
        XCTAssertEqual(store.item(id)?.popupFit, .fit)
        store.setPopupSize(.designed, for: id)
        XCTAssertEqual(store.item(id)?.popupSize, "designed")
        XCTAssertEqual(WebExtensionStore(directory: folder.appendingPathComponent("store")).item(id)?.popupFit, .designed)
        store.setPopupSize(.fit, for: id)
        XCTAssertNil(store.item(id)?.popupSize, "the default isn't stored")

        // A list saved before the setting existed, and one with a value
        // from a later version.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        old["popupSize"] = nil
        let older = try XCTUnwrap(JSONDecoder().decode(
            InstalledWebExtension.self, from: JSONSerialization.data(withJSONObject: old)
        ))
        XCTAssertEqual(older.popupFit, .fit)
        old["popupSize"] = "someday"
        let newer = try JSONDecoder().decode(InstalledWebExtension.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(newer.popupFit, .fit)
    }

    @MainActor
    func testAnArchiveInstallBecomesAFolderWithTheSameID() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ext-adopt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WebExtensionStore(directory: folder.appendingPathComponent("store"))
        let package = folder.appendingPathComponent("package.zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try zip.write(to: package)
        let id = UUID()
        let stamp = Date(timeIntervalSince1970: 1_000)
        let item = InstalledWebExtension(
            id: id, name: "Sample", version: "1.0", enabled: true, runsInPrivateTabs: false,
            installedAt: stamp, updatedAt: stamp, sourceURL: nil, sourceName: "sample.zip",
            packageName: "\(id.uuidString).zip", identity: "name:Sample",
            grantedPermissions: ["storage"], grantedMatchPatterns: []
        )
        try store.add(item, package: package)
        let archive = try XCTUnwrap(store.packageURL(of: item))

        let unpacked = folder.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: unpacked.appendingPathComponent("manifest.json"))
        try store.adoptFolder(unpacked, for: id)

        let after = try XCTUnwrap(store.item(id))
        XCTAssertTrue(after.isFolder)
        XCTAssertEqual(after.updatedAt, stamp)
        XCTAssertEqual(after.grantedPermissions, ["storage"])
        let moved = try XCTUnwrap(store.packageURL(of: after))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent("manifest.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
    }

    @MainActor
    func testFolderFilesStayInsideTheFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ext-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().appendingPathComponent("escaped.txt")) }
        defer { try? FileManager.default.removeItem(at: folder) }
        try WebExtensionStore.write(
            ["manifest.json": Data("{}".utf8), "js/a.js": Data("1".utf8), "../escaped.txt": Data("x".utf8)],
            into: folder
        )
        let files = try XCTUnwrap(WebExtensionStore.files(in: folder))
        XCTAssertEqual(Set(files.keys), ["manifest.json", "js/a.js"])
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: folder.deletingLastPathComponent().appendingPathComponent("escaped.txt").path
        ))
    }
}
