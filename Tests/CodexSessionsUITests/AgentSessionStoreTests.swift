import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class AgentSessionStoreTests: XCTestCase {
    @MainActor
    func testDefaultStoreRegistersClaudeProviderWithoutReadingItsSessions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AgentSessionStoreTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var preferences = AppPreferences()
        preferences.selectedAgent = .claudeCode
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        try PreferencesFile(url: preferencesURL).save(preferences)

        let store = AppStore(preferencesURL: preferencesURL, demo: false)

        XCTAssertTrue(store.selectedAgentCapabilities.contains(.readSessions))
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.resume))
        XCTAssertFalse(store.selectedAgentCapabilities.contains(.delete))
    }

    @MainActor
    func testClaudeFavoritesStaySeparateFromCodexAndCodexMutationsRemainUnavailable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AgentSessionStoreTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var preferences = AppPreferences()
        preferences.selectedAgent = .claudeCode
        preferences.favoriteSessions = ["shared-id", "codex-only"]
        preferences.favoriteSessionsByAgent[AgentID.claudeCode.rawValue] = ["shared-id"]
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        try PreferencesFile(url: preferencesURL).save(preferences)

        let provider = StoreTestAgentProvider()
        let registry = try AgentProviderRegistry(providers: [provider])
        let store = AppStore(
            preferencesURL: preferencesURL, demo: false, agentProviderRegistry: registry)
        let session = SessionRecord(
            id: "shared-id", projectPath: directory.path, title: "Claude session",
            createdAt: Date(), updatedAt: Date(), agentID: .claudeCode)
        store.sessions = [session]

        XCTAssertEqual(store.selectedAgent, .claudeCode)
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.delete))
        XCTAssertFalse(store.canDeleteSession)
        XCTAssertFalse(store.canArchiveSession)

        store.toggleFavorite(session)

        XCTAssertFalse(store.preferences.favoriteSessionIDs(for: .claudeCode).contains(session.id))
        XCTAssertEqual(store.preferences.favoriteSessionIDs(for: .codex), ["shared-id", "codex-only"])
        store.requestSessionDeletion(session)
        XCTAssertNil(store.pendingSessionDeletion)
    }
}

private actor StoreTestAgentProvider: AgentSessionProvider {
    nonisolated let descriptor = AgentDescriptor(
        id: .claudeCode, displayName: "Claude Code", symbol: "sparkle",
        capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete])

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        _ = showSubagents
        return SessionSnapshot(sessions: [], source: "test")
    }

    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript {
        _ = (session, includeTools, limit)
        return Transcript(messages: [])
    }

    nonisolated func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        guard session.agentID == .claudeCode else { return nil }
        return AgentResumeCommand(
            executable: "claude", arguments: ["--resume", session.id], workingDirectory: session.projectPath)
    }
}
