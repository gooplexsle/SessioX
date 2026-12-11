import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class AgentSessionStoreTests: XCTestCase {
    @MainActor
    func testDefaultStoreRegistersClaudeProviderWithArchiveAndDeleteCapabilities() throws {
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
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.archive))
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.delete))
    }

    @MainActor
    func testDefaultStoreRegistersOpenCodeProviderWithArchiveAndDeleteCapabilities() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenCodeAgentSessionStoreTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var preferences = AppPreferences()
        preferences.selectedAgent = .openCode
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        try PreferencesFile(url: preferencesURL).save(preferences)

        let store = AppStore(preferencesURL: preferencesURL, demo: false)

        XCTAssertTrue(store.selectedAgentCapabilities.contains(.readSessions))
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.viewTranscript))
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.resume))
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.archive))
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.delete))
        XCTAssertTrue(store.selectedAgentCapabilities.contains(.toolMessages))
        XCTAssertFalse(store.selectedAgentCapabilities.contains(.createSession))
    }

    @MainActor
    func testCachedAgentSwitchFallsBackWhenPreferredSessionIDIsMissingOrEmpty() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AgentSessionSelectionCacheTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var preferences = AppPreferences()
        preferences.selectedAgent = .claudeCode
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        try PreferencesFile(url: preferencesURL).save(preferences)

        let claudeSession = SessionRecord(
            id: "cached-claude-session", projectPath: directory.path, title: "Claude session",
            createdAt: Date(), updatedAt: Date(), agentID: .claudeCode)
        let openCodeSession = SessionRecord(
            id: "cached-opencode-session", projectPath: directory.path, title: "OpenCode session",
            createdAt: Date(), updatedAt: Date(), agentID: .openCode)
        let claudeProvider = StoreTestAgentProvider(agent: .claudeCode, sessions: [claudeSession])
        let openCodeProvider = StoreTestAgentProvider(agent: .openCode, sessions: [openCodeSession])
        let registry = try AgentProviderRegistry(providers: [claudeProvider, openCodeProvider])
        let store = AppStore(
            preferencesURL: preferencesURL, demo: false, agentProviderRegistry: registry)

        await store.refresh()
        XCTAssertEqual(store.selectedSessionID, claudeSession.id)

        store.selectAgent(.openCode)
        await waitForSelectedSession(openCodeSession.id, agent: .openCode, in: store)
        var openCodeLoadCount = await openCodeProvider.loadCount()
        XCTAssertEqual(openCodeLoadCount, 1)

        store.selectAgent(.claudeCode)
        await waitForSelectedSession(claudeSession.id, agent: .claudeCode, in: store)
        store.preferences.selectedSessionIDsByAgent[AgentID.openCode.rawValue] = "deleted-session"

        store.selectAgent(.openCode)
        await waitForSelectedSession(openCodeSession.id, agent: .openCode, in: store)
        XCTAssertEqual(store.selectedSession?.id, openCodeSession.id)
        openCodeLoadCount = await openCodeProvider.loadCount()
        XCTAssertEqual(openCodeLoadCount, 1, "Fresh cache restores should not reload sessions")

        store.selectAgent(.claudeCode)
        await waitForSelectedSession(claudeSession.id, agent: .claudeCode, in: store)
        store.preferences.selectedSessionIDsByAgent.removeValue(forKey: AgentID.openCode.rawValue)

        store.selectAgent(.openCode)
        await waitForSelectedSession(openCodeSession.id, agent: .openCode, in: store)
        XCTAssertEqual(store.selectedSession?.id, openCodeSession.id)
        openCodeLoadCount = await openCodeProvider.loadCount()
        XCTAssertEqual(openCodeLoadCount, 1, "An empty preference should use the cached selection")
        await store.shutdown()
    }

    @MainActor
    func testClaudeMutationsUseProviderAndFavoritesStaySeparateFromCodex() throws {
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
        XCTAssertTrue(store.canDeleteSession)
        XCTAssertTrue(store.canArchiveSession)

        store.toggleFavorite(session)

        XCTAssertFalse(store.preferences.favoriteSessionIDs(for: .claudeCode).contains(session.id))
        XCTAssertEqual(store.preferences.favoriteSessionIDs(for: .codex), ["shared-id", "codex-only"])
        store.requestSessionDeletion(session)
        XCTAssertEqual(store.pendingSessionDeletion?.sessions.map(\.id), [session.id])
        XCTAssertEqual(store.pendingSessionDeletion?.source, .listedSessions)
    }

    @MainActor
    private func waitForSelectedSession(_ identifier: String, agent: AgentID, in store: AppStore) async {
        for _ in 0..<100 {
            if store.selectedAgent == agent, !store.isLoading, store.selectedSessionID == identifier,
                store.lastRefreshed != nil
            {
                try? await Task.sleep(for: .milliseconds(30))
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for \(agent.displayName) session \(identifier)")
    }
}

private actor StoreTestAgentProvider: AgentSessionProvider {
    nonisolated let descriptor: AgentDescriptor
    private let sessions: [SessionRecord]
    private var loads = 0

    init(agent: AgentID = .claudeCode, sessions: [SessionRecord] = []) {
        let symbol: String
        switch agent {
        case .codex: symbol = "terminal"
        case .claudeCode: symbol = "sparkle"
        case .openCode: symbol = "curlybraces"
        }
        descriptor = AgentDescriptor(
            id: agent, displayName: agent.displayName, symbol: symbol,
            capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete])
        self.sessions = sessions
    }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        _ = showSubagents
        loads += 1
        return SessionSnapshot(sessions: sessions, source: "test")
    }

    func loadCount() -> Int { loads }

    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript {
        _ = (session, includeTools, limit)
        return Transcript(messages: [])
    }

    nonisolated func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        guard session.agentID == descriptor.id else { return nil }
        return AgentResumeCommand(
            executable: session.agentID == .openCode ? "opencode" : "claude",
            arguments: ["--resume", session.id], workingDirectory: session.projectPath)
    }
}
