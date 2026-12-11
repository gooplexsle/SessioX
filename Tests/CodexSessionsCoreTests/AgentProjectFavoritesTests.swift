import XCTest

@testable import CodexSessionsCore

final class AgentProjectFavoritesTests: XCTestCase {
    func testLegacyCodexProjectFavoritesDecodeAndRemainReadable() throws {
        let preferences = try JSONDecoder().decode(
            AppPreferences.self,
            from: Data(#"{"favoriteProjects":["/projects/codex"]}"#.utf8))

        XCTAssertEqual(preferences.favoriteProjects, ["/projects/codex"])
        XCTAssertEqual(preferences.favoriteProjectPaths(for: .codex), ["/projects/codex"])
        XCTAssertEqual(preferences.favoriteProjectPaths(for: .claudeCode), [])
        XCTAssertEqual(preferences.favoriteProjectsByAgent, [:])
    }

    func testAgentProjectFavoritesAreIsolatedAndCodexGetterUnionsLegacyAndAgentValues() {
        var preferences = AppPreferences()
        preferences.favoriteProjects = ["/projects/legacy"]
        preferences.favoriteProjectsByAgent = [
            AgentID.codex.rawValue: ["/projects/codex-only"],
            AgentID.claudeCode.rawValue: ["/projects/claude"],
        ]

        XCTAssertEqual(preferences.favoriteProjectPaths(for: .codex), ["/projects/legacy", "/projects/codex-only"])
        XCTAssertEqual(preferences.favoriteProjectPaths(for: .claudeCode), ["/projects/claude"])
    }

    func testAgentProjectFavoritesPersistThroughJSONRoundTrip() throws {
        var preferences = AppPreferences()
        preferences.setFavoriteProjectPaths(["/projects/codex"], for: .codex)
        preferences.setFavoriteProjectPaths(["/projects/claude"], for: .claudeCode)

        let encoded = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: encoded)

        XCTAssertEqual(decoded.favoriteProjectPaths(for: .codex), ["/projects/codex"])
        XCTAssertEqual(decoded.favoriteProjectPaths(for: .claudeCode), ["/projects/claude"])
    }

    func testCodexSetterWritesLegacyFieldAndClearsCodexDictionaryEntry() throws {
        var preferences = AppPreferences()
        preferences.favoriteProjectsByAgent = [
            AgentID.codex.rawValue: ["/projects/old-codex"],
            AgentID.claudeCode.rawValue: ["/projects/claude"],
        ]

        preferences.setFavoriteProjectPaths(["/projects/new-codex"], for: .codex)

        XCTAssertEqual(preferences.favoriteProjects, ["/projects/new-codex"])
        XCTAssertNil(preferences.favoriteProjectsByAgent[AgentID.codex.rawValue])
        XCTAssertEqual(preferences.favoriteProjectsByAgent[AgentID.claudeCode.rawValue], ["/projects/claude"])

        let encoded = try JSONEncoder().encode(preferences)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["favoriteProjects"] as? [String], ["/projects/new-codex"])
        let byAgent = try XCTUnwrap(object["favoriteProjectsByAgent"] as? [String: [String]])
        XCTAssertNil(byAgent[AgentID.codex.rawValue])
        XCTAssertEqual(byAgent[AgentID.claudeCode.rawValue], ["/projects/claude"])
    }
}
