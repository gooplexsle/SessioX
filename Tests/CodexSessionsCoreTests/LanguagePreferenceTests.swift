import XCTest

@testable import CodexSessionsCore

final class LanguagePreferenceTests: XCTestCase {
    func testMissingAndUnknownLanguageUseSystem() throws {
        for json in ["{}", "{\"language\":null}", "{\"language\":\"future-language\"}"] {
            let preferences = try JSONDecoder().decode(AppPreferences.self, from: Data(json.utf8))
            XCTAssertEqual(preferences.language, .system)
        }
    }

    func testLanguageSelectionRoundTripsWithoutChangingOtherPreferences() throws {
        for language in AppLanguage.allCases {
            var preferences = AppPreferences()
            preferences.language = language
            preferences.favoriteProjects = ["/projects/favorite"]
            preferences.knownProjects = ["/projects/empty"]
            preferences.terminal = .iterm2
            let encoded = try JSONEncoder().encode(preferences)
            let decoded = try JSONDecoder().decode(AppPreferences.self, from: encoded)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])

            XCTAssertEqual(object["language"] as? String, language.rawValue)
            XCTAssertEqual(decoded.language, language)
            XCTAssertEqual(decoded.favoriteProjects, preferences.favoriteProjects)
            XCTAssertEqual(decoded.knownProjects, preferences.knownProjects)
            XCTAssertEqual(decoded.terminal, .iterm2)
        }
    }

    func testExplicitLanguagesHaveNativeNamesAndMatchingLocales() {
        XCTAssertEqual(AppLanguage.simplifiedChinese.title, "简体中文")
        XCTAssertEqual(AppLanguage.english.title, "English")
        XCTAssertEqual(AppLanguage.simplifiedChinese.locale.identifier, "zh-Hans")
        XCTAssertEqual(AppLanguage.english.locale.identifier, "en")
        XCTAssertEqual(
            AppLanguage.system.locale.identifier,
            Bundle.main.preferredLocalizations.first ?? Locale.autoupdatingCurrent.identifier)
    }
}
