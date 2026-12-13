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

    func testAServiceWorkerRunsTheLayerFirst() throws {
        let folder = try newFolder()
        try Data(#"{"manifest_version":3,"background":{"service_worker":"js/bg.js"}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let background = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(background["service_worker"] as? String, "js/zbrowser-compat-worker.js")
        let wrapper = try String(contentsOf: folder.appendingPathComponent("js/zbrowser-compat-worker.js"), encoding: .utf8)
        XCTAssertEqual(wrapper, "importScripts(\"/zbrowser-compat.js\", \"/js/bg.js\");\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("zbrowser-compat.js").path))
        // Again changes nothing more.
        XCTAssertTrue(try ExtensionCompatLayer.apply(to: folder))
        let again = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(again["service_worker"] as? String, "js/zbrowser-compat-worker.js")
    }

    func testAModuleWorkerImportsTheLayerFirst() throws {
        let folder = try newFolder()
        try Data(#"{"background":{"service_worker":"bg.js","type":"module"}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try ExtensionCompatLayer.apply(to: folder)
        let wrapper = try String(contentsOf: folder.appendingPathComponent("zbrowser-compat-worker.js"), encoding: .utf8)
        XCTAssertEqual(wrapper, "import \"/zbrowser-compat.js\";\nimport \"/bg.js\";\n")
    }

    func testBackgroundScriptsAndPagesGetTheLayer() throws {
        let folder = try newFolder()
        try Data(#"{"background":{"scripts":["background.js"]}}"#.utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        try Data("<!DOCTYPE html><html><head><title>P</title></head><body></body></html>".utf8)
            .write(to: folder.appendingPathComponent("popup.html"))
        try ExtensionCompatLayer.apply(to: folder)
        let background = try XCTUnwrap(try manifest(in: folder)["background"] as? [String: Any])
        XCTAssertEqual(background["scripts"] as? [String], ["zbrowser-compat.js", "background.js"])
        let popup = try String(contentsOf: folder.appendingPathComponent("popup.html"), encoding: .utf8)
        let head = ExtensionCompatLayer.tag + ExtensionCompatLayer.viewport
        XCTAssertEqual(popup, "<!DOCTYPE html><html><head>\(head)<title>P</title></head><body></body></html>")
        XCTAssertEqual(ExtensionCompatLayer.withTag(popup), popup)
        XCTAssertEqual(ExtensionCompatLayer.withTag("<div></div>"), head + "<div></div>")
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

    func testADamagedFileIsRefused() throws {
        var bytes = [UInt8](zip([("a.txt", Data("hello".utf8), false)]))
        bytes[30 + 5] ^= 0xFF
        let folder = try newFolder()
        XCTAssertThrowsError(try ExtensionArchive.extract(Data(bytes), to: folder))
    }

    // MARK: - The script

    func testMissingFeaturesGetStandInsAndBlockingListenersJustWatch() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var chrome = {
          runtime: { id: "x", getManifest: function () { return { permissions: ["offscreen", "sidePanel"] }; } },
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
        """)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("chrome.webRequest.onBeforeSendHeaders.spec.join()").toString(), "requestHeaders")
        XCTAssertEqual(context.evaluateScript("typeof chrome.offscreen.createDocument").toString(), "function")
        XCTAssertEqual(context.evaluateScript("typeof chrome.sidePanel.setOptions").toString(), "function")
    }

    func testStandInsAreOnlyForExtensionsThatAskForThem() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("var chrome = { runtime: { id: \"x\", getManifest: function () { return {}; } } };")
        context.evaluateScript(ExtensionCompatLayer.script)
        XCTAssertNil(context.exception)
        XCTAssertEqual(context.evaluateScript("typeof chrome.offscreen").toString(), "undefined")
        XCTAssertEqual(context.evaluateScript("typeof chrome.sidePanel").toString(), "undefined")
        XCTAssertEqual(context.evaluateScript("typeof chrome.runtime.requestUpdateCheck").toString(), "function")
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
