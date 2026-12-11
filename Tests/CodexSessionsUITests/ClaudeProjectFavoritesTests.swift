import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class ClaudeProjectFavoritesTests: XCTestCase {
    @MainActor
    func testClaudeProjectFavoriteIsIsolatedFromCodexAcrossAgentSwitches() async throws {
        let fixture = try ClaudeProjectFavoritesFixture()
        defer { fixture.remove() }

        let codexProjectPath = ProjectPath.canonical(
            fixture.directory.appendingPathComponent("codex-project", isDirectory: true).path)
        let claudeProjectPath = ProjectPath.canonical(
            fixture.directory.appendingPathComponent("claude-project", isDirectory: true).path)
        var preferences = AppPreferences()
        preferences.setFavoriteProjectPaths([codexProjectPath], for: .codex)
        try PreferencesFile(url: fixture.preferencesURL).save(preferences)

        let repository = SessionRepository(client: ClaudeProjectFavoritesCodexClient(projectPath: codexProjectPath))
        let claudeProvider = ClaudeProjectFavoritesProvider(projectPath: claudeProjectPath)
        let registry = try AgentProviderRegistry(providers: [claudeProvider])
        let store = AppStore(
            repository: repository, preferencesURL: fixture.preferencesURL, demo: false,
            agentProviderRegistry: registry)

        await store.refresh()
        XCTAssertEqual(store.projects.map(\.path), [codexProjectPath])
        XCTAssertTrue(try XCTUnwrap(store.projects.first).isFavorite)

        store.selectAgent(.claudeCode)
        await waitForRefresh(store, agent: .claudeCode)
        XCTAssertEqual(store.projects.map(\.path), [claudeProjectPath])
        XCTAssertFalse(try XCTUnwrap(store.projects.first).isFavorite)

        store.toggleProjectFavorite(claudeProjectPath)

        XCTAssertTrue(try XCTUnwrap(store.projects.first).isFavorite)
        XCTAssertEqual(store.preferences.favoriteProjectPaths(for: .claudeCode), [claudeProjectPath])
        XCTAssertEqual(store.preferences.favoriteProjectPaths(for: .codex), [codexProjectPath])

        store.removeProject(claudeProjectPath)
        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertTrue(store.preferences.favoriteProjectPaths(for: .claudeCode).isEmpty)
        XCTAssertEqual(store.preferences.favoriteProjectPaths(for: .codex), [codexProjectPath])
        store.restoreProject(claudeProjectPath)
        XCTAssertEqual(store.projects.map(\.path), [claudeProjectPath])
        XCTAssertFalse(try XCTUnwrap(store.projects.first).isFavorite)
        store.toggleProjectFavorite(claudeProjectPath)
        XCTAssertTrue(try XCTUnwrap(store.projects.first).isFavorite)

        store.selectAgent(.codex)
        await waitForRefresh(store, agent: .codex)
        XCTAssertEqual(store.projects.map(\.path), [codexProjectPath])
        XCTAssertTrue(try XCTUnwrap(store.projects.first).isFavorite)

        store.selectAgent(.claudeCode)
        await waitForRefresh(store, agent: .claudeCode)
        XCTAssertEqual(store.projects.map(\.path), [claudeProjectPath])
        XCTAssertTrue(try XCTUnwrap(store.projects.first).isFavorite)

        store.toggleProjectFavorite(claudeProjectPath)

        XCTAssertFalse(try XCTUnwrap(store.projects.first).isFavorite)
        XCTAssertTrue(store.preferences.favoriteProjectPaths(for: .claudeCode).isEmpty)
        XCTAssertEqual(store.preferences.favoriteProjectPaths(for: .codex), [codexProjectPath])
        await store.shutdown()
    }

    @MainActor
    private func waitForRefresh(
        _ store: AppStore, agent: AgentID, file: StaticString = #filePath, line: UInt = #line
    ) async {
        for _ in 0..<200 {
            if store.selectedAgent == agent, !store.isLoading, store.lastRefreshed != nil {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(agent.displayName) refresh", file: file, line: line)
    }
}

private struct ClaudeProjectFavoritesFixture {
    let directory: URL
    let preferencesURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ClaudeProjectFavoritesTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        preferencesURL = directory.appendingPathComponent("preferences.json")
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private actor ClaudeProjectFavoritesCodexClient: AppServerRequesting {
    private let projectPath: String

    init(projectPath: String) { self.projectPath = projectPath }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        guard method == "thread/list" else {
            throw AppServerFailure(message: "Unexpected method: \(method)")
        }
        let threads: [JSONValue] =
            params["archived"] == .bool(true)
            ? []
            : [
                .object([
                    "id": .string("codex-session"), "cwd": .string(projectPath),
                    "createdAt": .number(1), "updatedAt": .number(2), "source": .string("cli"),
                ])
            ]
        return .object(["data": .array(threads), "nextCursor": .null])
    }
}

private actor ClaudeProjectFavoritesProvider: AgentSessionProvider {
    nonisolated let descriptor = AgentDescriptor(
        id: .claudeCode, displayName: "Claude Code", symbol: "sparkle",
        capabilities: [.readSessions, .viewTranscript])
    private let projectPath: String

    init(projectPath: String) { self.projectPath = projectPath }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        _ = showSubagents
        let session = SessionRecord(
            id: "claude-session", projectPath: projectPath, title: "Claude session",
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
            agentID: .claudeCode)
        return SessionSnapshot(sessions: [session], source: "claude-project-favorites-test")
    }

    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript {
        _ = (session, includeTools, limit)
        return Transcript(messages: [])
    }

    nonisolated func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        _ = session
        return nil
    }
}
