import Compression
import JavaScriptCore
import XCTest
@testable import ZenCompanion

final class WebExtensionCompatTests: XCTestCase {
    // MARK: - Archives

    /// A ZIP archive of [files]: deflated where asked, stored otherwise.
    private func zip(_ files: [(name: String, data: Data, deflate: Bool)]) -> Data {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16((v >> 16) & 0xFFFF) }
        var body: [UInt8] = []
        var central: [UInt8] = []
        for file in files {
            let raw = [UInt8](file.data)
            var stored = raw
            var method = 0
            if file.deflate, !raw.isEmpty {
                var out = [UInt8](repeating: 0, count: raw.count + 64)
                let size = compression_encode_buffer(&out, out.count, raw, raw.count, nil, COMPRESSION_ZLIB)
                stored = Array(out.prefix(size))
                method = 8
            }
            let name = [UInt8](file.name.utf8)
            let offset = body.count
            let crc = Int(ExtensionArchive.crc32(file.data))
            body += le32(0x0403_4B50) + le16(20) + le16(0) + le16(method) + le32(0) + le32(crc)
                + le32(stored.count) + le32(raw.count) + le16(name.count) + le16(0) + name + stored
            central += le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(method) + le32(0) + le32(crc)
                + le32(stored.count) + le32(raw.count) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0)
                + le32(0) + le32(offset) + name
        }
        let end = le32(0x0605_4B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count)
            + le32(central.count) + le32(body.count) + le16(0)
        return Data(body + central + end)
    }

    private func newFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testAnArchiveUnpacksStoredAndDeflatedFiles() throws {
        let script = Data(String(repeating: "console.log('hello');\n", count: 50).utf8)
        let archive = zip([
            ("manifest.json", Data("{\"name\":\"x\"}".utf8), false),
            ("js/", Data(), false),
            ("js/background.js", script, true),
        ])
        let folder = try newFolder()
        try ExtensionArchive.extract(archive, to: folder)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("manifest.json")), Data("{\"name\":\"x\"}".utf8))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("js/background.js")), script)
    }

    func testNamesLeavingTheFolderAreRefused() throws {
        XCTAssertNil(ExtensionArchive.safePath("../escaped.txt"))
        XCTAssertNil(ExtensionArchive.safePath("/etc/passwd"))
        XCTAssertNil(ExtensionArchive.safePath("a/../../b"))
        XCTAssertEqual(ExtensionArchive.safePath("./a/b.js"), "a/b.js")
        let folder = try newFolder()
        let archive = zip([("..\\escaped.txt", Data("x".utf8), false)])
        XCTAssertThrowsError(try ExtensionArchive.extract(archive, to: folder)) { error in
            XCTAssertEqual(error as? ExtensionArchive.Failure, .unsafeName)
        }
    }

    func testSomethingElseIsNotAnArchive() {
        XCTAssertThrowsError(try ExtensionArchive.extract(Data("not a zip".utf8), to: FileManager.default.temporaryDirectory))
    }

    // MARK: - Adding the layer

    private func manifest(in folder: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAServiceWorkerRunsAsABackgroundPage() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"background":{"service_worker":"js/bg.js"}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let background = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertNil(background["service_worker"])
        XCTAssertNil(background["persistent"])
        XCTAssertNil(background["scripts"])
        XCTAssertEqual(background["page"] as? String, "js/zbrowser-background.html")
        let page = try String(contentsOf: folder.appendingPathComponent("js/zbrowser-background.html"), encoding: .utf8)
        XCTAssertTrue(page.contains(#"<script src="/zbrowser-compat.js"></script><meta name="viewport" content="width=device-width, initial-scale=1"><script src="/zbrowser-worker-env.js"></script><script src="/js/bg.js"></script>"#))
        let environment = try String(contentsOf: folder.appendingPathComponent("zbrowser-worker-env.js"), encoding: .utf8)
        XCTAssertTrue(environment.contains(#"["/js/"][0]"#))
        // Again changes nothing.
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let again = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(again["page"] as? String, "js/zbrowser-background.html")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("js/zbrowser-background.html"), encoding: .utf8), page)
    }

    func testAnEarlierWorkerWrapperBecomesABackgroundPage() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"background":{"service_worker":"zbrowser-compat-worker.js"}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try Data("// zbrowser-original: background.js\nimportScripts(\"/zbrowser-compat.js\");\n".utf8)
            .write(to: folder.appendingPathComponent("zbrowser-compat-worker.js"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let background = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(background["page"] as? String, "zbrowser-background.html")
        XCTAssertNil(background["service_worker"])
        let page = try String(contentsOf: folder.appendingPathComponent("zbrowser-background.html"), encoding: .utf8)
        XCTAssertTrue(page.contains(#"<script src="/background.js"></script>"#))
    }

    func testAModuleWorkerRunsInAPageAfterTheLayer() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"background":{"service_worker":"bg.js","type":"module"}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try ExtensionCompatLayer.apply(to: folder)
        let background = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(background["page"] as? String, "zbrowser-background.html")
        XCTAssertNil(background["type"])
        XCTAssertNil(background["service_worker"])
        let page = try String(contentsOf: folder.appendingPathComponent("zbrowser-background.html"), encoding: .utf8)
        XCTAssertTrue(page.contains(#"<script src="/zbrowser-compat.js"></script><meta name="viewport" content="width=device-width, initial-scale=1"><script src="/zbrowser-worker-env.js"></script><script type="module" src="/bg.js"></script>"#))
    }

    func testTheLayerAsksToMessageTheAppAndTheReviewHidesIt() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"permissions":["storage"]}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        XCTAssertEqual(try manifest(in: folder)["permissions"] as? [String], ["storage", "nativeMessaging"], "added once")
        XCTAssertTrue(ExtensionCompatLayer.isCurrent(in: folder))
        XCTAssertEqual(ExtensionCompatLayer.authorPermissions(["storage", "nativeMessaging"], in: folder), ["storage"])

        // Asked for by its authors: kept, and listed.
        let own = try newFolder()
        try Data(#"{"manifest_version":3,"permissions":["nativeMessaging"]}"#.utf8)
            .write(to: own.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: own))
        XCTAssertEqual(try manifest(in: own)["permissions"] as? [String], ["nativeMessaging"])
        XCTAssertEqual(ExtensionCompatLayer.authorPermissions(["nativeMessaging"], in: own), ["nativeMessaging"])
    }

    func testFirefoxBackgroundScriptsWinOverTheWorker() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"background":{"service_worker":"sw.js","scripts":["bg.js"]}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try ExtensionCompatLayer.apply(to: folder)
        let background = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(background["scripts"] as? [String], ["zbrowser-compat.js", "bg.js"])
        XCTAssertNil(background["service_worker"])
    }

    func testBackgroundScriptsAndPagesGetTheLayerAndBecomeNonPersistent() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":2,"background":{"scripts":["background.js"]}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try Data("<!DOCTYPE html><html><head><title>P</title></head><body></body></html>".utf8)
            .write(to: folder.appendingPathComponent("popup.html"))
        try ExtensionCompatLayer.apply(to: folder)
        let background = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(background["scripts"] as? [String], ["zbrowser-compat.js", "background.js"])
        XCTAssertEqual(background["persistent"] as? Bool, false)
        let popup = try String(contentsOf: folder.appendingPathComponent("popup.html"), encoding: .utf8)
        let head = ExtensionCompatLayer.tag + ExtensionCompatLayer.viewport
        XCTAssertEqual(popup, "<!DOCTYPE html><html><head>\(head)<title>P</title></head><body></body></html>")
        XCTAssertEqual(ExtensionCompatLayer.withTag(popup), popup)
        XCTAssertEqual(ExtensionCompatLayer.withTag("<div></div>"), head + "<div></div>")

        // MV2 background.page with explicit persistent: true also becomes false on iOS.
        let pageFolder = try newFolder()
        try Data(#"{"manifest_version":2,"background":{"page":"background/index.html","persistent":true}}"#.utf8)
            .write(to: pageFolder.appendingPathComponent("manifest.json"))
        try ExtensionCompatLayer.apply(to: pageFolder)
        let pageBackground = try XCTUnwrap(try manifest(in: pageFolder)["background"] as? [String: Any])
        XCTAssertEqual(pageBackground["persistent"] as? Bool, false)
    }

    /// The button's popup is fitted to the phone; a page with its own
    /// viewport keeps it.
    func testThePopupIsFittedToThePhone() throws {
        let folder = try newFolder()
        try Data(#"{"action":{"default_popup":"ui/popup.html"}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("ui"), withIntermediateDirectories: true)
        let own = #"<html><head><meta name="viewport" content="width=400"></head></html>"#
        try Data(own.utf8).write(to: folder.appendingPathComponent("ui/popup.html"))
        try Data(own.utf8).write(to: folder.appendingPathComponent("ui/other.html"))
        try ExtensionCompatLayer.apply(to: folder)
        let popup = try String(contentsOf: folder.appendingPathComponent("ui/popup.html"), encoding: .utf8)
        XCTAssertTrue(popup.contains(ExtensionCompatLayer.popupStyleTag))
        XCTAssertFalse(popup.contains(ExtensionCompatLayer.viewport))
        let other = try String(contentsOf: folder.appendingPathComponent("ui/other.html"), encoding: .utf8)
        XCTAssertFalse(other.contains(ExtensionCompatLayer.popupStyleTag))
        XCTAssertTrue(ExtensionCompatLayer.isCurrent(in: folder))
        XCTAssertEqual(ExtensionCompatLayer.popupPaths(in: ["browser_action": ["default_popup": "/p.html?x=1"]]), ["p.html"])
    }

    func testContentScriptsGetTheStandInsFirst() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"content_scripts":[{"matches":["<all_urls>"],"js":["a.js"]},{"matches":["<all_urls>"],"js":["m.js"],"world":"MAIN"},{"matches":["<all_urls>"],"css":["c.css"]}]}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let entries = try XCTUnwrap(try manifest(in: folder)["content_scripts"] as? [[String: Any]])
        XCTAssertEqual(entries[0]["js"] as? [String], [ExtensionCompatLayer.contentScriptName, "a.js"])
        XCTAssertEqual(entries[1]["js"] as? [String], ["m.js"], "page-world scripts are left alone")
        XCTAssertNil(entries[2]["js"])
        let helper = try String(contentsOf: folder.appendingPathComponent(ExtensionCompatLayer.contentScriptName), encoding: .utf8)
        XCTAssertEqual(helper, ExtensionCompatLayer.contentScript)
        XCTAssertTrue(ExtensionCompatLayer.isCurrent(in: folder))

        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var setTimeout = function (f) { f(); return 1; }, clearTimeout = function () {};")
        context.evaluateScript(helper)
        context.evaluateScript("var left = -1; requestIdleCallback(function (d) { left = d.timeRemaining(); });")
        XCTAssertNil(context.exception)
        XCTAssertGreaterThanOrEqual(context.evaluateScript("left").toInt32(), 0)
    }

    func testScriptsPagesMayLoadGetTheStandInsFirst() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"web_accessible_resources":[{"resources":["e.js","/s.js","u.js","x/*.js","p.png"],"matches":["<all_urls>"]}]}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try Data("a();".utf8).write(to: folder.appendingPathComponent("e.js"))
        try Data("b();".utf8).write(to: folder.appendingPathComponent("s.js"))
        try Data("\"use strict\";c();".utf8).write(to: folder.appendingPathComponent("u.js"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let read = { (name: String) in try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        XCTAssertEqual(try read("e.js"), ExtensionCompatLayer.pagePrefix + "a();", "added once")
        XCTAssertEqual(try read("s.js"), ExtensionCompatLayer.pagePrefix + "b();")
        XCTAssertEqual(try read("u.js"), "\"use strict\";c();", "strict mode kept")
        XCTAssertEqual(ExtensionCompatLayer.pagePrefix.filter { $0 == "\n" }.count, 1)
        XCTAssertTrue(ExtensionCompatLayer.isCurrent(in: folder))
        XCTAssertEqual(ExtensionCompatLayer.pageResourceScripts(in: ["web_accessible_resources": ["m.js", "i.png"]]), ["m.js"])

        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var setTimeout = function (f) { f(); return 1; }, clearTimeout = function () {}; function a() {}")
        context.evaluateScript(try read("e.js"))
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("typeof requestIdleCallback").toString(), "function")

        try Data("a();".utf8).write(to: folder.appendingPathComponent("e.js"))
        XCTAssertFalse(ExtensionCompatLayer.isCurrent(in: folder), "an older package is prepared again")
    }

    func testSitesAnExtensionBridgesDontSeeAPageRuntime() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"content_scripts":[{"matches":["https://*/*"],"js":["all.js"]},{"matches":["https://account.example.com/*","https://pass.example.com/*"],"js":["external.js"]},{"matches":["https://*/*"],"js":["w.js"],"world":"MAIN"}]}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let entries = try XCTUnwrap(try manifest(in: folder)["content_scripts"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 4, "added once")
        let bridge = try XCTUnwrap(entries.last)
        XCTAssertEqual(bridge["js"] as? [String], [ExtensionCompatLayer.pageBridgeName])
        XCTAssertEqual(bridge["matches"] as? [String], ["https://account.example.com/*", "https://pass.example.com/*"])
        XCTAssertEqual(bridge["world"] as? String, "MAIN")
        XCTAssertEqual(bridge["run_at"] as? String, "document_start")
        XCTAssertTrue(ExtensionCompatLayer.isCurrent(in: folder))

        let connectable = try newFolder()
        try Data(#"{"manifest_version":3,"externally_connectable":{"matches":["https://account.example.com/*"]},"content_scripts":[{"matches":["https://account.example.com/*"],"js":["external.js"]}]}"#.utf8)
            .write(to: connectable.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: connectable))
        XCTAssertEqual((try manifest(in: connectable)["content_scripts"] as? [[String: Any]])?.count, 1)

        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var window = this; this.browser = { runtime: { sendMessage: function () {} } }; this.chrome = this.browser;")
        context.evaluateScript(ExtensionCompatLayer.pageBridge)
        XCTAssertNil(context.exception)
        XCTAssertTrue(context.evaluateScript("(window.browser ?? window.chrome)?.runtime?.sendMessage === undefined").toBool())
    }

    func testInjectedFilesGetTheStandInsFirst() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var document = { readyState: "complete" };
        var location = { protocol: "webkit-extension:", host: "x", pathname: "/_generated_background_page.html" };
        var calls = [];
        var chrome = { runtime: { id: "x", getManifest: function () { return {}; },
            onMessage: { addListener: function () {}, removeListener: function () {}, hasListener: function () { return false; } } },
          scripting: { executeScript: function (d) { calls.push(d.files ? d.files.join(",") : "func"); return Promise.resolve([]); } } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        context.evaluateScript("""
        chrome.scripting.executeScript({ target: { tabId: 1 }, files: ["client.js"] });
        chrome.scripting.executeScript({ target: { tabId: 1 }, files: ["w.js"], world: "MAIN" });
        chrome.scripting.executeScript({ target: { tabId: 1 }, func: function () {} });
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("calls.join('|')").toString(),
                       "\(ExtensionCompatLayer.contentScriptName),client.js|\(ExtensionCompatLayer.pageIdleName),w.js|func")
    }

    func testAManifestWithCommentsGetsTheLayer() throws {
        let folder = try newFolder()
        let text = "{\n  // a comment\n  \"name\": \"x // not a comment\", /* another */\n  \"version\": \"1\"\n}"
        try Data(text.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any]
        )
        XCTAssertEqual(manifest["name"] as? String, "x // not a comment")
        XCTAssertEqual(manifest["version"] as? String, "1")
    }

    func testANotJSONManifestIsLeftAlone() throws {
        let folder = try newFolder()
        let text = "not json"
        try Data(text.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        XCTAssertFalse(try ExtensionCompatLayer.apply(to: folder))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("manifest.json"), encoding: .utf8), text)
    }

    // MARK: - App Store apps

    private func ipa(_ files: [(name: String, data: Data, deflate: Bool)]) throws -> URL {
        let file = try newFolder().appendingPathComponent("app.ipa")
        try zip(files).write(to: file)
        return file
    }

    func testAnAppsSafariExtensionIsTakenOutOfItsIPA() throws {
        let appex = "Payload/Some App.app/PlugIns/Some Extension.appex/"
        let manifest = Data(#"{"manifest_version": 3, "name": "X", "version": "1"}"#.utf8)
        let file = try ipa([
            ("Payload/Some App.app/Some App", Data("program".utf8), false),
            ("Payload/Some App.app/Info.plist", Data("<plist/>".utf8), false),
            ("Payload/Some App.app/PlugIns/Widgets.appex/Widgets", Data("program".utf8), false),
            (appex + "Some Extension", Data("program".utf8), false),
            (appex + "Info.plist", Data("<plist/>".utf8), false),
            (appex + "_CodeSignature/CodeResources", Data("signature".utf8), false),
            (appex + "manifest.json", manifest, true),
            (appex + "scripts/content.js", Data("void 0;".utf8), true),
            (appex + "_locales/en/messages.json", Data("{}".utf8), false),
        ])
        let out = try newFolder().appendingPathComponent("package", isDirectory: true)
        XCTAssertEqual(try AppStoreExtension.extract(fromIPA: file, to: out), "Some App")
        func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: out.appendingPathComponent(path).path) }
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("manifest.json")), manifest)
        XCTAssertTrue(has("scripts/content.js"))
        XCTAssertTrue(has("_locales/en/messages.json"))
        XCTAssertFalse(has("Some Extension"), "the program stays out")
        XCTAssertFalse(has("Info.plist"))
        XCTAssertFalse(has("_CodeSignature"))
        XCTAssertFalse(has("Widgets"))
    }

    func testAnAppWithoutASafariExtensionIsRefused() throws {
        let file = try ipa([
            ("Payload/Some App.app/Some App", Data("program".utf8), false),
            ("Payload/Some App.app/PlugIns/Widgets.appex/Widgets", Data("program".utf8), false),
            ("Payload/Some App.app/web/manifest.json", Data("{}".utf8), false),
        ])
        let out = try newFolder().appendingPathComponent("package", isDirectory: true)
        XCTAssertThrowsError(try AppStoreExtension.extract(fromIPA: file, to: out)) { error in
            XCTAssertEqual(error as? AppStoreExtension.Failure, .noSafariExtension)
        }
    }

    func testTheShallowestManifestInAnAppIsItsExtension() {
        let root = AppStoreExtension.extensionRoot(among: [
            "Payload/A.app/PlugIns/B.appex/Resources/manifest.json",
            "Payload/A.app/PlugIns/B.appex/Resources/vendor/lib/manifest.json",
            "Payload/A.app/PlugIns/C.appex/manifest.json",
        ])
        XCTAssertEqual(root?.base, "Payload/A.app/PlugIns/C.appex")
        let deeper = AppStoreExtension.extensionRoot(among: ["Payload/A.app/PlugIns/B.appex/Resources/manifest.json"])
        XCTAssertEqual(deeper?.base, "Payload/A.app/PlugIns/B.appex/Resources")
        XCTAssertEqual(deeper?.appex, "Payload/A.app/PlugIns/B.appex")
        XCTAssertNil(AppStoreExtension.place(of: "Payload/A.app/web/manifest.json"))
    }

    func testADamagedFileIsRefused() throws {
        var bytes = [UInt8](zip([("a.txt", Data("hello".utf8), false)]))
        bytes[30 + 5] ^= 0xFF
        let folder = try newFolder()
        XCTAssertThrowsError(try ExtensionArchive.extract(Data(bytes), to: folder))
    }

    // MARK: - The script

    @available(iOS 18.4, *)
    func testAnAppThatIsntHereSaysNoAtOnceThenLaterAndLater() {
        for count in 1...3 { XCTAssertEqual(WebExtensionHost.nativeRefusalDelay(afterRecentCalls: count), 0) }
        XCTAssertEqual(WebExtensionHost.nativeRefusalDelay(afterRecentCalls: 4), 0.25)
        XCTAssertEqual(WebExtensionHost.nativeRefusalDelay(afterRecentCalls: 8), 1.25)
        XCTAssertEqual(WebExtensionHost.nativeRefusalDelay(afterRecentCalls: 50), 3, "never more than 3 s")
    }

    @available(iOS 18.4, *)
    func testABackgroundBusyForMostOfAMinuteIsFlagged() {
        let calm = Array(repeating: (busy: 800.0, lines: 2), count: 6)
        XCTAssertFalse(WebExtensionHost.isBusy(calm))
        XCTAssertFalse(WebExtensionHost.isBusy(Array(repeating: (busy: 9_000.0, lines: 0), count: 4)), "under a minute yet")
        XCTAssertTrue(WebExtensionHost.isBusy(calm + Array(repeating: (busy: 6_000.0, lines: 0), count: 5)))
        XCTAssertTrue(WebExtensionHost.isBusy(Array(repeating: (busy: 0.0, lines: 120), count: 5)), "a flood of log lines")
        XCTAssertFalse(WebExtensionHost.isBusy(Array(repeating: (busy: 4_000.0, lines: 50), count: 5)))
    }

    func testTheExtensionDoesntSeeNativeMessagingAndTheLogIsThrottled() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var sent = [], timers = [];
        var setTimeout = function (f) { f(); return 1; }, clearTimeout = function () {};
        var setInterval = function (f) { timers.push(f); return 1; };
        var chrome = {
          runtime: {
            id: "x",
            getManifest: function () { return { permissions: ["storage", "nativeMessaging", "scripting"] }; },
            sendNativeMessage: function (app, body) { sent.push([app, body]); return Promise.resolve(); },
            connectNative: function () {}
          },
          permissions: {
            contains: function () { return Promise.resolve(true); },
            getAll: function () { return Promise.resolve({ permissions: ["storage", "nativeMessaging"], origins: [] }); }
          }
        };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertNil(context.exception)
        let checks = """
        var out = {};
        out.dispose = typeof Symbol.dispose === "symbol" && typeof Symbol.asyncDispose === "symbol";
        out.hidden = chrome.runtime.sendNativeMessage === undefined && chrome.runtime.connectNative === undefined;
        out.manifest = chrome.runtime.getManifest().permissions.join(",");
        out.world = chrome.scripting && chrome.scripting.ExecutionWorld.MAIN;
        chrome.permissions.contains({ permissions: ["nativeMessaging"] }).then(function (v) { out.native = v; });
        chrome.permissions.contains({ permissions: ["storage"] }).then(function (v) { out.storage = v; });
        chrome.permissions.getAll().then(function (v) { out.all = v.permissions.join(","); });
        for (var i = 0; i < 200; i++) __zbrowserReport("the same failure");
        for (var j = 0; j < 100; j++) __zbrowserReport("failure " + j);
        out.lines = sent.filter(function (s) { return s[1].zbrowserLog; }).length;
        out.beat = sent.some(function (s) { return s[1].zbrowserBeat; }) && timers.length >= 2;
        out.onlyLog = sent.every(function (s) { return s[0] === "zbrowser.log"; });
        """
        context.evaluateScript(checks)
        XCTAssertNil(context.exception)
        let out = try XCTUnwrap(context.objectForKeyedSubscript("out"))
        XCTAssertTrue(out.forProperty("dispose").toBool())
        XCTAssertTrue(out.forProperty("hidden").toBool())
        XCTAssertEqual(out.forProperty("manifest").toString(), "storage,scripting")
        XCTAssertEqual(out.forProperty("world").toString(), "MAIN", "a stand-in when scripting isn't granted")
        XCTAssertFalse(out.forProperty("native").toBool())
        XCTAssertTrue(out.forProperty("storage").toBool())
        XCTAssertEqual(out.forProperty("all").toString(), "storage")
        XCTAssertEqual(out.forProperty("lines").toInt32(), 30, "the same line once, at most 30 a minute")
        XCTAssertTrue(out.forProperty("beat").toBool(), "the background beats")
        XCTAssertTrue(out.forProperty("onlyLog").toBool())
    }

    func testMissingFeaturesGetStandInsAndBlockingListenersJustWatch() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var chrome = {
          runtime: { id: "x", getManifest: function () { return { permissions: ["offscreen", "sidePanel", "privacy", "notifications"] }; } },
          extension: {},
          scripting: {},
          storage: { local: {} },
          webNavigation: {},
          webRequest: {
            onBeforeSendHeaders: {
              addListener: function (callback, filter, spec) {
                if (spec && spec.indexOf("blocking") >= 0) throw new Error("blocking isn't supported");
                this.spec = spec;
              }
            }
          }
        };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertNil(context.exception)
        context.evaluateScript("""
        chrome.runtime.onUpdateAvailable.addListener(function () {});
        chrome.webRequest.onBeforeSendHeaders.addListener(function () {}, { urls: ["<all_urls>"] }, ["blocking", "requestHeaders"]);
        chrome.webRequest.onAuthRequired.addListener(function () {}, { urls: ["<all_urls>"] }, ["blocking"]);
        chrome.webNavigation.onHistoryStateUpdated.addListener(function () {});
        chrome.notifications.onClicked.addListener(function () {});
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("chrome.webRequest.onBeforeSendHeaders.spec.join()").toString(), "requestHeaders")
        XCTAssertEqual(context.evaluateScript("typeof chrome.offscreen.createDocument").toString(), "function")
        XCTAssertEqual(context.evaluateScript("chrome.offscreen.Reason.CLIPBOARD").toString(), "CLIPBOARD")
        XCTAssertEqual(context.evaluateScript("typeof chrome.sidePanel.setOptions").toString(), "function")
        XCTAssertEqual(context.evaluateScript("typeof chrome.runtime.setUninstallURL").toString(), "function")
        XCTAssertEqual(context.evaluateScript("typeof chrome.runtime.getContexts").toString(), "function")
        XCTAssertEqual(context.evaluateScript("chrome.runtime.ContextType.OFFSCREEN_DOCUMENT").toString(), "OFFSCREEN_DOCUMENT")
        XCTAssertEqual(context.evaluateScript("typeof chrome.extension.isAllowedFileSchemeAccess").toString(), "function")
        XCTAssertEqual(context.evaluateScript("chrome.scripting.ExecutionWorld.MAIN").toString(), "MAIN")
        XCTAssertEqual(context.evaluateScript("typeof chrome.storage.managed.get").toString(), "function")
        XCTAssertEqual(context.evaluateScript("typeof chrome.privacy.services.passwordSavingEnabled.get").toString(), "function")
        XCTAssertEqual(context.evaluateScript("chrome.webRequest.OnHeadersReceivedOptions.EXTRA_HEADERS").toString(), "extraHeaders")
    }

    func testFrozenWebKitLikeHostObjectsPatchViaPrototype() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var seenSpecs = [];
        var EventProto = {
          addListener: function (cb, filter, spec) {
            if (spec && spec.indexOf("blocking") >= 0) throw new Error("blocking not supported");
            seenSpecs.push(spec ? spec.join(",") : "");
          }
        };
        var NamespaceProto = {};
        var RuntimeProto = { id: "x", getManifest: function () { return { permissions: ["offscreen"] }; } };
        var ScriptingProto = {};
        var webReqEvent = Object.freeze(Object.create(EventProto));
        var otherEvent = Object.freeze(Object.create(EventProto));
        var runtimeObj = Object.freeze(Object.create(RuntimeProto));
        var scriptingObj = Object.freeze(Object.create(ScriptingProto));
        var webReqObj = Object.freeze({ onBeforeSendHeaders: webReqEvent });
        var chrome = Object.freeze(Object.assign(Object.create(NamespaceProto), {
          runtime: runtimeObj,
          scripting: scriptingObj,
          webRequest: webReqObj
        }));
        var browser = Object.freeze(Object.assign(Object.create(NamespaceProto), {
          runtime: Object.freeze(Object.create(RuntimeProto)),
          scripting: Object.freeze(Object.create(ScriptingProto)),
          webRequest: Object.freeze({ onBeforeSendHeaders: Object.freeze(Object.create(EventProto)) })
        }));
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("chrome.scripting.ExecutionWorld.ISOLATED").toString(), "ISOLATED")
        XCTAssertEqual(context.evaluateScript("browser.scripting.ExecutionWorld.ISOLATED").toString(), "ISOLATED")
        XCTAssertEqual(context.evaluateScript("chrome.offscreen.Reason.DOM_PARSER").toString(), "DOM_PARSER")
        XCTAssertEqual(context.evaluateScript("browser.offscreen.Reason.DOM_PARSER").toString(), "DOM_PARSER")
        XCTAssertEqual(context.evaluateScript("typeof chrome.runtime.setUninstallURL").toString(), "function")
        XCTAssertEqual(context.evaluateScript("typeof browser.runtime.setUninstallURL").toString(), "function")
        // webRequest event strips blocking on both chrome and browser; non-webRequest events pass through unchanged.
        context.evaluateScript("""
        chrome.webRequest.onBeforeSendHeaders.addListener(function () {}, { urls: ["<all_urls>"] }, ["blocking", "requestHeaders"]);
        browser.webRequest.onBeforeSendHeaders.addListener(function () {}, { urls: ["<all_urls>"] }, ["blocking", "asyncBlocking", "extraHeaders"]);
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("seenSpecs.join('|')").toString(), "requestHeaders|extraHeaders")
        context.evaluateScript("""
        var otherThrew = false;
        try { otherEvent.addListener(function () {}, {}, ["blocking"]); } catch (e) { otherThrew = true; }
        """)
        XCTAssertTrue(context.evaluateScript("otherThrew").toBool())
    }

    func testStandInsAreOnlyForExtensionsThatAskForThem() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var chrome = { runtime: { id: \"x\", getManifest: function () { return {}; } } };")
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("typeof chrome.offscreen").toString(), "undefined")
        XCTAssertEqual(context.evaluateScript("typeof chrome.sidePanel").toString(), "undefined")
        XCTAssertEqual(context.evaluateScript("typeof chrome.privacy").toString(), "undefined")
        XCTAssertEqual(context.evaluateScript("typeof chrome.notifications").toString(), "undefined")
        XCTAssertEqual(context.evaluateScript("typeof chrome.runtime.requestUpdateCheck").toString(), "function")
    }

    func testUnansweredMessagesAndPrintedErrorsAreKept() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var kept = [];
        var console = { error: function () { this.printed = true; } };
        var chrome = { runtime: {
          id: "x",
          getManifest: function () { return {}; },
          sendMessage: function (message, callback) {
            this.lastError = { message: "Could not establish connection. Receiving end does not exist." };
            callback(undefined);
            this.lastError = undefined;
          }
        } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertNil(context.exception)
        context.evaluateScript("""
        var answered = false;
        chrome.runtime.sendMessage({ type: "get" }, function () { answered = true; });
        kept.push(__zbrowserLastError);
        console.error("Worker failed", "again");
        kept.push(__zbrowserLastError);
        """)
        XCTAssertNil(context.exception)
        XCTAssertTrue(context.evaluateScript("answered && console.printed").toBool())
        XCTAssertEqual(
            context.evaluateScript("kept[0]").toString(),
            "runtime.sendMessage (get): Could not establish connection. Receiving end does not exist."
        )
        XCTAssertEqual(context.evaluateScript("kept[1]").toString(), "[console.error] Worker failed again")
    }

    func testAnswersThatAreErrorsAreKept() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var chrome = { runtime: {
          id: "x",
          getManifest: function () { return {}; },
          sendMessage: function (message, callback) {
            callback({ type: "error", error: "Context#worker has not been initialized" });
          }
        } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        context.evaluateScript("chrome.runtime.sendMessage({ type: \"CLIENT_INIT\" }, function () {});")
        XCTAssertNil(context.exception)
        XCTAssertEqual(
            context.evaluateScript("__zbrowserLastError").toString(),
            "runtime.sendMessage (CLIENT_INIT) was answered with an error: Context#worker has not been initialized"
        )
    }

    func testMissingPromisesAndFailingListenersAreKept() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var kept = [];
        var added = [];
        var chrome = { runtime: {
          id: "x",
          getManifest: function () { return {}; },
          onMessage: {
            addListener: function (f) { added.push(f); },
            removeListener: function (f) { added.splice(added.indexOf(f), 1); },
            hasListener: function (f) { return added.indexOf(f) >= 0; }
          },
          sendMessage: function (id, message) { return undefined; }
        } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        context.evaluateScript("""
        chrome.runtime.sendMessage("x", { type: "CLIENT_INIT" });
        kept.push(__zbrowserLastError);
        __zbrowserLastError = "";
        chrome.runtime.sendMessage("x", { type: "CLIENT_INIT" });
        kept.push(__zbrowserLastError);
        function listener() { throw new Error("broken"); }
        var before = added.length;
        chrome.runtime.onMessage.addListener(listener);
        try { added[before]({ type: "PING" }); } catch (e) {}
        kept.push(__zbrowserLastError);
        var has = chrome.runtime.onMessage.hasListener(listener);
        chrome.runtime.onMessage.removeListener(listener);
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(
            context.evaluateScript("kept[0]").toString(),
            "runtime.sendMessage (CLIENT_INIT) returned nothing instead of a promise"
        )
        XCTAssertEqual(context.evaluateScript("kept[1]").toString(), "", "said once per kind of message")
        XCTAssertTrue(context.evaluateScript("kept[2]").toString().hasPrefix("runtime.onMessage (PING) listener threw: "))
        XCTAssertTrue(context.evaluateScript("has && added.length === before").toBool())
    }

    func testExtensionPagesWaitForTheBackground() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var timers = [];
        function setTimeout(f) { timers.push(f); return timers.length; }
        function clearTimeout() {}
        var document = { readyState: "complete" };
        var location = { protocol: "webkit-extension:", host: "x", pathname: "/popup.html" };
        var started = false, sent = [], replies = [];
        var chrome = { runtime: {
          id: "x",
          getManifest: function () { return {}; },
          onMessage: { addListener: function () {}, removeListener: function () {}, hasListener: function () { return false; } },
          sendMessage: function () {
            var message = typeof arguments[0] === "string" ? arguments[1] : arguments[0];
            sent.push(message);
            if (!started) return Promise.resolve(undefined);
            return Promise.resolve(message.__zbrowserPing ? true : "ready");
          }
        } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        context.evaluateScript("chrome.runtime.sendMessage('x', { type: 'CLIENT_INIT' }).then(function (r) { replies.push(r); });")
        XCTAssertEqual(context.evaluateScript("sent.length").toInt32(), 1, "only the check went out")
        context.evaluateScript("started = true; var due = timers; timers = []; due.forEach(function (f) { f(); });")
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("JSON.stringify(replies)").toString(), "[\"ready\"]")
        XCTAssertEqual(context.evaluateScript("sent[sent.length - 1].type").toString(), "CLIENT_INIT")
        XCTAssertTrue(context.evaluateScript("__zbrowserLastError").toString().hasPrefix("runtime.sendMessage: waited "))
    }

    func testPagesThatGetAFreshRuntimeAreStillWatched() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var document = { readyState: "complete" };
        var location = { protocol: "webkit-extension:", host: "x", pathname: "/popup.html" };
        var sent = 0;
        var runtimeMethods = {
          getManifest: function () { return {}; },
          sendMessage: function () { sent++; return Promise.resolve("ok"); }
        };
        var api = {};
        Object.defineProperty(api, "runtime", { enumerable: true, get: function () {
          var runtime = Object.create(runtimeMethods);
          runtime.id = "x";
          runtime.onMessage = { addListener: function () {}, removeListener: function () {}, hasListener: function () { return false; } };
          return runtime;
        } });
        var chrome = api, browser = api;
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertEqual(context.evaluateScript("!!chrome.runtime.sendMessage.__zbrowser").toBool(), true)
        context.evaluateScript("chrome.runtime.sendMessage('x', { type: 'CLIENT_INIT' });")
        XCTAssertNil(context.exception)
        XCTAssertTrue(context.evaluateScript("__zbrowserLastError").toString()
            .hasPrefix("first runtime.sendMessage (CLIENT_INIT)"))
    }

    func testExtensionPagesKeepTheirAPIGlobals() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var document = { readyState: "complete" };
        var location = { protocol: "webkit-extension:", host: "x", pathname: "/_generated_background_page.html" };
        var api = { runtime: { id: "x", getManifest: function () { return {}; },
          onMessage: { addListener: function () {}, removeListener: function () {}, hasListener: function () { return false; } } } };
        this.chrome = api;
        this.browser = api;
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        context.evaluateScript("""
        (function () { "use strict";
          globalThis.browser = new Proxy(api, { get: function () { return undefined; } }); })();
        """)
        XCTAssertNil(context.exception)
        XCTAssertTrue(context.evaluateScript("browser === api && chrome === api && !!browser.runtime").toBool())
        XCTAssertEqual(context.evaluateScript("__zbrowserLastError").toString(),
                       "kept browser in place: the extension tried to replace it")
    }

    func testTheBackgroundAnswersThePagesCheck() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var document = { readyState: "complete" };
        var location = { protocol: "webkit-extension:", host: "x", pathname: "/_generated_background_page.html" };
        var added = [], sent = 0;
        var chrome = { runtime: {
          id: "x",
          getManifest: function () { return {}; },
          onMessage: { addListener: function (f) { added.push(f); }, removeListener: function () {}, hasListener: function () { return false; } },
          sendMessage: function () { sent++; return Promise.resolve("direct"); }
        } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        context.evaluateScript("""
        var check = added[0]({ __zbrowserPing: true });
        var other = added[0]({ type: "CLIENT_INIT" });
        chrome.runtime.sendMessage({ type: "X" });
        """)
        XCTAssertNil(context.exception)
        XCTAssertTrue(context.evaluateScript("typeof check.then === 'function' && other === undefined").toBool())
        XCTAssertEqual(context.evaluateScript("sent").toInt32(), 1, "the background's own messages aren't held")
    }

    func testTheBackgroundKeepsMessagesNoListenerAnswered() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var timers = [];
        function setTimeout(f) { timers.push(f); return timers.length; }
        function clearTimeout() {}
        var document = { readyState: "complete" };
        var location = { protocol: "webkit-extension:", host: "x", pathname: "/_generated_background_page.html" };
        var added = [];
        var chrome = { runtime: {
          id: "x",
          getManifest: function () { return {}; },
          onMessage: { addListener: function (f) { added.push(f); }, removeListener: function () {}, hasListener: function () { return false; } },
          sendMessage: function () { return Promise.resolve(); }
        } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        context.evaluateScript("""
        chrome.runtime.onMessage.addListener(function (m) { return m.type === "KNOWN" ? Promise.resolve(1) : undefined; });
        var sender = { id: "x", url: "webkit-extension://x/popup.html" };
        added.forEach(function (f) { f({ type: "KNOWN" }, sender); });
        added.forEach(function (f) { f({ type: "UNKNOWN" }, sender); });
        timers.forEach(function (f) { f(); });
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(
            context.evaluateScript("__zbrowserLastError").toString(),
            "runtime.onMessage (UNKNOWN): none of its 2 listeners answered (from webkit-extension://x/popup.html, same extension)"
        )
    }

    func testCommentsAreTakenOutsideStringsOnly() {
        XCTAssertEqual(
            ExtensionCompatLayer.withoutComments("{\"a\": \"/* x */ \\\" // y\" // z\n}"),
            "{\"a\": \"/* x */ \\\" // y\" \n}"
        )
    }

    func testFeaturesWebKitHasAreLeftAsTheyAre() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var own = { addListener: function () {} };
        var chrome = { runtime: { onUpdateAvailable: own } };
        """)
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertTrue(context.evaluateScript("chrome.runtime.onUpdateAvailable === own").toBool())
    }
}
