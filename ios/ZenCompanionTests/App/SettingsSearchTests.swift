import XCTest
@testable import ZenCompanion

final class SettingsSearchTests: XCTestCase {
    /// The `ios` folder, read from the sources the tests were built from.
    private static let ios = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let languages = ["de", "es", "fr", "it", "pt-BR", "ru", "zh-Hans"]

    // MARK: - The index matches the pages

    func testIdsAreUnique() {
        let ids = SettingsSearchItem.all.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count)
    }

    func testEveryAnchoredRowIsFoundAndEveryResultHasItsRow() throws {
        let code = try settingsSources()
        let anchored = Set(Self.matches(#"\.settingsAnchor\("([^"]+)"\)"#, in: code))
        let indexed = Set(SettingsSearchItem.all.compactMap(\.anchor))
        XCTAssertEqual(anchored.subtracting(indexed), [], "rows search doesn't find")
        XCTAssertEqual(indexed.subtracting(anchored), [], "results that point at no row")
    }

    func testEverySwitchOnASettingsPageIsFound() throws {
        let code = try settingsSources()
        let switches = Set(Self.matches(#"SettingsToggleRow\(\s*title: "((?:[^"\\]|\\.)*)""#, in: code).map(Self.unescaped))
        // Switches for one script or extension, not settings of their own.
        let perItem: Set<String> = ["Run this script", "Run in private tabs", "Turn on this extension", "Pinned in the menu"]
        let indexed = Set(SettingsSearchItem.all.map(\.title))
        XCTAssertEqual(switches.subtracting(indexed).subtracting(perItem), [], "add these to SettingsSearchItem.all")
    }

    func testTitlesAndExtraWordsAreTranslated() throws {
        let strings = try catalog()
        let titles = Set(SettingsSearchItem.all.flatMap { [$0.title, $0.page.title] })
        for key in titles {
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            for language in Self.languages {
                XCTAssertNotNil(localizations[language], "\(key) in \(language)")
            }
        }
        let ids = Set(SettingsSearchItem.all.map(\.id))
        let prefix = "settings_search.keywords."
        let keywordKeys = strings.keys.filter { $0.hasPrefix(prefix) }
        XCTAssertFalse(keywordKeys.isEmpty)
        for key in keywordKeys {
            XCTAssertTrue(ids.contains(String(key.dropFirst(prefix.count))), "\(key) belongs to no result")
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            for language in ["en"] + Self.languages {
                XCTAssertNotNil(localizations[language], "\(key) in \(language)")
            }
        }
    }

    // MARK: - Matching

    private let items = [
        SettingsSearchItem(id: "webrtc", title: "Block WebRTC", page: .vpn, anchor: "webrtc", symbol: "x"),
        SettingsSearchItem(id: "vpn", title: "Browser VPN", page: .vpn, anchor: "vpn", symbol: "x"),
        SettingsSearchItem(id: "keep", title: "Keep pages open", page: .pagesTabs, anchor: "keep", symbol: "x"),
    ]

    private func results(_ query: String) -> [String] {
        SettingsSearch.results(for: query, in: items) { item in
            SettingsSearch.Texts(
                title: item.title,
                page: item.page == .vpn ? "Browser VPN" : "Pages & tabs",
                keywords: item.id == "keep" ? "battery, background" : ""
            )
        }.map(\.id)
    }

    func testTitlesComeBeforePagesAndExtraWords() {
        XCTAssertEqual(results("vpn"), ["vpn", "webrtc"], "a title word first, then the page")
        XCTAssertEqual(results("Bröwser"), ["vpn", "webrtc"], "accents and case don't matter")
        XCTAssertEqual(results("batt"), ["keep"], "extra words find it")
        XCTAssertEqual(results("keep open"), ["keep"], "every word, in any place")
        XCTAssertEqual(results("keep vpn"), [])
        XCTAssertEqual(results("   "), [])
    }

    // MARK: - Helpers

    private func settingsSources() throws -> String {
        let folder = Self.ios.appendingPathComponent("ZenCompanion/Settings")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        XCTAssertFalse(names.isEmpty, "the Settings sources")
        return try names
            .map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
    }

    private func catalog() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.ios.appendingPathComponent("Shared/Localizable.xcstrings"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(json["strings"] as? [String: Any])
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// `\u{2019}` as the character it stands for.
    private static func unescaped(_ literal: String) -> String {
        var result = literal
        while let match = result.range(of: #"\\u\{[0-9A-Fa-f]+\}"#, options: .regularExpression) {
            let hex = result[match].dropFirst(3).dropLast()
            let character = UInt32(hex, radix: 16).flatMap(Unicode.Scalar.init).map(String.init) ?? ""
            result.replaceSubrange(match, with: character)
        }
        return result
    }
}
