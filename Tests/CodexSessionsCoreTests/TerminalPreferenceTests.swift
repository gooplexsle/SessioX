import Foundation
import XCTest

@testable import CodexSessionsCore

final class TerminalPreferenceTests: XCTestCase {
    func testSelectableTerminalsKeepStableIdentitiesAndApplicationTargets() {
        XCTAssertEqual(Set(TerminalApplication.allCases), [.ghostty, .terminal, .iterm2])
        XCTAssertEqual(TerminalApplication.iterm2.id, "iterm2")
        XCTAssertEqual(TerminalApplication.iterm2.name, "iTerm2")
        XCTAssertEqual(TerminalApplication.iterm2.bundleIdentifier, "com.googlecode.iterm2")
        XCTAssertEqual(TerminalApplication.ghostty.bundleIdentifier, "com.mitchellh.ghostty")
        XCTAssertEqual(TerminalApplication.terminal.bundleIdentifier, "com.apple.Terminal")
    }

    func testITermPreferencePersistsAlongsideExistingPreferences() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "TerminalPreference-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = PreferencesFile(url: directory.appendingPathComponent("preferences.json"))
        var preferences = AppPreferences()
        preferences.terminal = .iterm2
        preferences.favoriteProjects = ["/work/项目"]
        preferences.favoriteSessions = ["saved-session"]
        preferences.codexHomePath = "/data/Codex Home"
        preferences.appearance = "dark"

        try file.save(preferences)

        let serialized = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file.url))
        XCTAssertEqual(serialized["terminal"].string, "iterm2")
        let restored = try file.load()
        XCTAssertEqual(restored.terminal, .iterm2)
        XCTAssertEqual(restored.favoriteProjects, preferences.favoriteProjects)
        XCTAssertEqual(restored.favoriteSessions, preferences.favoriteSessions)
        XCTAssertEqual(restored.codexHomePath, preferences.codexHomePath)
        XCTAssertEqual(restored.appearance, preferences.appearance)
    }

    func testLegacyTerminalPreferencesRetainTheirSelection() throws {
        for terminal in [TerminalApplication.ghostty, .terminal] {
            let data = Data("{\"terminal\":\"\(terminal.rawValue)\",\"favoriteSessions\":[\"legacy-session\"]}".utf8)
            let restored = try JSONDecoder().decode(AppPreferences.self, from: data)
            XCTAssertEqual(restored.terminal, terminal)
            XCTAssertEqual(restored.favoriteSessions, ["legacy-session"])
        }
    }

    func testAbsentTerminalPreferenceKeepsGhosttyDefault() throws {
        let restored = try JSONDecoder().decode(AppPreferences.self, from: Data("{\"appearance\":\"dark\"}".utf8))
        XCTAssertEqual(restored.terminal, .ghostty)
        XCTAssertEqual(restored.appearance, "dark")
        XCTAssertEqual(AppPreferences().terminal, .ghostty)
    }
}
