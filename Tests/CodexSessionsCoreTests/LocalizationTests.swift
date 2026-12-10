import XCTest

@testable import CodexSessionsCore

final class LocalizationTests: XCTestCase {
    func testMissingLocalizationUsesSourceKey() {
        XCTAssertEqual(L10n.string("未翻译的测试文本"), "未翻译的测试文本")
    }

    func testLocalizedFormatArgumentsAreSubstituted() {
        XCTAssertEqual(L10n.string("已删除 %ld 个会话", 3), "已删除 3 个会话")
    }

    func testExplicitLanguageUsesMatchingTranslationAndFormat() throws {
        let fixture = try LocalizationFixture()
        defer { fixture.remove() }

        XCTAssertEqual(
            L10n.localizedString("会话 ID", language: .english, bundle: fixture.bundle), "Session ID")
        XCTAssertEqual(
            L10n.localizedString("会话 ID", language: .simplifiedChinese, bundle: fixture.bundle), "会话 ID")
        XCTAssertEqual(
            L10n.localizedString(
                "已删除 %ld 个会话", arguments: [3], language: .english, bundle: fixture.bundle),
            "Deleted 3 sessions")
        XCTAssertEqual(
            L10n.localizedString(
                "已删除 %ld 个会话", arguments: [3], language: .simplifiedChinese, bundle: fixture.bundle),
            "已删除 3 个会话")
    }

    func testLanguageSwitchDoesNotReusePreviousSelection() throws {
        let fixture = try LocalizationFixture()
        defer { fixture.remove() }
        let previousLanguage = L10n.language
        defer { L10n.setLanguage(previousLanguage) }

        L10n.setLanguage(.english)
        XCTAssertEqual(
            L10n.localizedString("会话 ID", language: L10n.language, bundle: fixture.bundle), "Session ID")
        L10n.setLanguage(.simplifiedChinese)
        XCTAssertEqual(
            L10n.localizedString("会话 ID", language: L10n.language, bundle: fixture.bundle), "会话 ID")
        L10n.setLanguage(.system)
        XCTAssertEqual(L10n.language, .system)
    }

    func testMissingKeyAndMissingLanguageUseSourceKey() throws {
        let fixture = try LocalizationFixture(languages: ["en"])
        defer { fixture.remove() }

        XCTAssertEqual(
            L10n.localizedString("未翻译的测试文本", language: .english, bundle: fixture.bundle), "未翻译的测试文本")
        XCTAssertEqual(
            L10n.localizedString("会话 ID", language: .simplifiedChinese, bundle: fixture.bundle), "会话 ID")
    }

    func testSystemLanguagePreservesBundleSelectionAndSystemFormatting() throws {
        let fixture = try LocalizationFixture()
        defer { fixture.remove() }
        let key = "已删除 %ld 个会话"
        let expected = String(
            format: fixture.bundle.localizedString(forKey: key, value: key, table: nil),
            locale: Locale.current, arguments: [3])

        XCTAssertEqual(
            L10n.localizedString(key, arguments: [3], language: .system, bundle: fixture.bundle), expected)
    }
}

private struct LocalizationFixture {
    let directory: URL
    let bundle: Bundle

    init(languages: [String] = ["en", "zh-Hans"]) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessioX-Localization-\(UUID().uuidString).bundle", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let info: [String: Any] = [
                "CFBundleIdentifier": "test.sessiox.localization.\(UUID().uuidString)",
                "CFBundlePackageType": "BNDL",
                "CFBundleDevelopmentRegion": "en",
                "CFBundleLocalizations": languages,
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: directory.appendingPathComponent("Info.plist"))
            for language in languages {
                let localizedDirectory = directory.appendingPathComponent(language + ".lproj", isDirectory: true)
                try FileManager.default.createDirectory(at: localizedDirectory, withIntermediateDirectories: true)
                let translations =
                    language == "en"
                    ? ["会话 ID": "Session ID", "已删除 %ld 个会话": "Deleted %ld sessions"]
                    : ["会话 ID": "会话 ID", "已删除 %ld 个会话": "已删除 %ld 个会话"]
                try PropertyListSerialization.data(fromPropertyList: translations, format: .xml, options: 0)
                    .write(to: localizedDirectory.appendingPathComponent("Localizable.strings"))
            }
            bundle = try XCTUnwrap(Bundle(url: directory))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        self.directory = directory
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
