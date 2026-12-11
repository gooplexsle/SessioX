import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class AgentSessionSnapshotCacheTests: XCTestCase {
    @MainActor
    func testFastAgentSwitchesRestoreCachedSnapshotsAndExplicitRefreshReloads() async throws {
        let fixture = try SnapshotCacheFixture()
        defer { fixture.remove() }

        let firstProject = fixture.directory.appendingPathComponent("codex-project-one", isDirectory: true)
        let secondProject = fixture.directory.appendingPathComponent("codex-project-two", isDirectory: true)
        try FileManager.default.createDirectory(at: firstProject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondProject, withIntermediateDirectories: true)
        let firstProjectPath = ProjectPath.canonical(firstProject.path)
        let secondProjectPath = ProjectPath.canonical(secondProject.path)
        let codexIDs = ["cached-codex-one", "cached-codex-two"]
        let codexClient = SnapshotCacheCodexClient(threads: [
            codexThread(codexIDs[0], cwd: firstProjectPath),
            codexThread(codexIDs[1], cwd: secondProjectPath),
        ])
        let claudeProvider = SnapshotCacheClaudeProvider(
            sessions: [
                claudeSession("cached-claude-one", directory: fixture.directory),
                claudeSession("cached-claude-two", directory: fixture.directory),
            ])
        let registry = try AgentProviderRegistry(providers: [claudeProvider])
        let store = AppStore(
            repository: SessionRepository(client: codexClient), preferencesURL: fixture.preferencesURL,
            demo: false, agentProviderRegistry: registry)

        await store.refresh()
        XCTAssertEqual(store.selectedAgent, .codex)
        XCTAssertEqual(store.sessions.map(\.id), codexIDs)
        assertCodexProjectCounts(store, firstProjectPath: firstProjectPath, secondProjectPath: secondProjectPath)
        let codexRefreshedAt = try XCTUnwrap(store.lastRefreshed)
        let initialCodexLoadCount = await codexClient.activeLoadCount()

        store.search = "cached-codex"
        store.selectAgent(.claudeCode)
        XCTAssertEqual(store.search, "", "Changing agents should clear the previous agent's search filter")
        await waitForSessions(store, agent: .claudeCode, sessionIDs: ["cached-claude-one", "cached-claude-two"])
        XCTAssertEqual(store.visibleSessions.count, 2)
        let claudeRefreshedAt = try XCTUnwrap(store.lastRefreshed)
        var claudeLoadCount = await claudeProvider.loadCount()
        var codexLoadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(claudeLoadCount, 1)
        XCTAssertEqual(codexLoadCount, initialCodexLoadCount)

        store.search = "cached-claude"
        store.selectAgent(.codex)
        XCTAssertEqual(store.search, "", "Switching back should clear the Claude Code search filter")
        XCTAssertEqual(store.sessions.map(\.id), codexIDs, "Switching to a cached agent should restore immediately")
        XCTAssertEqual(store.visibleSessions.map(\.id), codexIDs)
        XCTAssertEqual(store.lastRefreshed, codexRefreshedAt)
        assertCodexProjectCounts(store, firstProjectPath: firstProjectPath, secondProjectPath: secondProjectPath)

        store.selectAgent(.claudeCode)
        XCTAssertEqual(
            store.sessions.map(\.id), ["cached-claude-one", "cached-claude-two"],
            "Switching back to Claude Code should restore its cached sessions immediately")
        XCTAssertEqual(store.lastRefreshed, claudeRefreshedAt)

        await allowScheduledAgentRefreshesToSettle()
        claudeLoadCount = await claudeProvider.loadCount()
        codexLoadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(codexLoadCount, initialCodexLoadCount, "A fresh Codex cache hit should not reload")
        XCTAssertEqual(claudeLoadCount, 1, "A fresh Claude Code cache hit should not reload")
        XCTAssertEqual(store.selectedAgent, .claudeCode)
        XCTAssertEqual(store.sessions.map(\.id), ["cached-claude-one", "cached-claude-two"])

        store.selectAgent(.codex)
        XCTAssertEqual(store.sessions.map(\.id), codexIDs, "Codex sessions should remain available on a cache hit")
        XCTAssertEqual(store.lastRefreshed, codexRefreshedAt)
        assertCodexProjectCounts(store, firstProjectPath: firstProjectPath, secondProjectPath: secondProjectPath)
        await allowScheduledAgentRefreshesToSettle()
        claudeLoadCount = await claudeProvider.loadCount()
        codexLoadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(codexLoadCount, initialCodexLoadCount)
        XCTAssertEqual(claudeLoadCount, 1)
        XCTAssertEqual(store.sessions.map(\.id), codexIDs)
        assertCodexProjectCounts(store, firstProjectPath: firstProjectPath, secondProjectPath: secondProjectPath)

        let codexRefreshedBeforeExplicitRefresh = try XCTUnwrap(store.lastRefreshed)
        try await Task.sleep(for: .milliseconds(20))
        await store.refresh()

        claudeLoadCount = await claudeProvider.loadCount()
        codexLoadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(claudeLoadCount, 1)
        XCTAssertEqual(codexLoadCount, initialCodexLoadCount + 1, "An explicit refresh should bypass the cache")
        XCTAssertEqual(store.sessions.map(\.id), codexIDs)
        assertCodexProjectCounts(store, firstProjectPath: firstProjectPath, secondProjectPath: secondProjectPath)
        let codexRefreshedAfterExplicitRefresh = try XCTUnwrap(store.lastRefreshed)
        XCTAssertGreaterThan(codexRefreshedAfterExplicitRefresh, codexRefreshedBeforeExplicitRefresh)

        store.selectAgent(.claudeCode)
        await waitForSessions(store, agent: .claudeCode, sessionIDs: ["cached-claude-one", "cached-claude-two"])
        store.selectAgent(.codex)
        XCTAssertEqual(
            store.lastRefreshed, codexRefreshedAfterExplicitRefresh,
            "The refreshed timestamp should be retained in the Codex cache")
        await allowScheduledAgentRefreshesToSettle()
        codexLoadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(codexLoadCount, initialCodexLoadCount + 1, "Restoring the fresh Codex cache should not reload")
        await store.shutdown()
    }

    @MainActor
    func testEmptyCodexRefreshDoesNotBecomeAFreshCacheHit() async throws {
        let fixture = try SnapshotCacheFixture()
        defer { fixture.remove() }

        let projectPath = ProjectPath.canonical(fixture.directory.path)
        let codexClient = SnapshotCacheCodexClient(
            threads: [codexThread("initial-codex-session", cwd: projectPath)],
            subsequentActiveResponses: [[]])
        let claudeProvider = SnapshotCacheClaudeProvider(
            sessions: [claudeSession("cached-claude-session", directory: fixture.directory)])
        let registry = try AgentProviderRegistry(providers: [claudeProvider])
        let store = AppStore(
            repository: SessionRepository(client: codexClient), preferencesURL: fixture.preferencesURL,
            demo: false, agentProviderRegistry: registry)

        await store.refresh()
        XCTAssertEqual(store.sessions.map(\.id), ["initial-codex-session"])
        let initialLoadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(initialLoadCount, 1)

        await store.refresh()
        XCTAssertTrue(store.sessions.isEmpty, "The successful empty response should be displayed")
        let refreshedAt = try XCTUnwrap(store.lastRefreshed)
        let emptyRefreshLoadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(emptyRefreshLoadCount, 2)

        store.selectAgent(.claudeCode)
        await waitForSessions(store, agent: .claudeCode, sessionIDs: ["cached-claude-session"])
        store.selectAgent(.codex)

        for _ in 0..<200 {
            let loadCount = await codexClient.activeLoadCount()
            if loadCount >= 3, !store.isLoading, store.lastRefreshed.map({ $0 > refreshedAt }) == true {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let reloadCount = await codexClient.activeLoadCount()
        XCTAssertEqual(reloadCount, 3, "An empty Codex snapshot must trigger a new request after switching back")
        XCTAssertFalse(store.isLoading)
        XCTAssertTrue(store.sessions.isEmpty, "The subsequent empty response remains the displayed result")
        XCTAssertGreaterThan(try XCTUnwrap(store.lastRefreshed), refreshedAt)
        await store.shutdown()
    }

    @MainActor
    func testSoftEmptyCodexRefreshKeepsLastKnownSessionsUntilManualRefresh() async throws {
        let fixture = try SnapshotCacheFixture()
        defer { fixture.remove() }

        let projectPath = ProjectPath.canonical(fixture.directory.path)
        let codexClient = SnapshotCacheCodexClient(
            threads: [codexThread("initial-codex-session", cwd: projectPath)],
            subsequentActiveResponses: [[], [], []], suspendedActiveLoadIndices: [1])
        let claudeProvider = SnapshotCacheClaudeProvider(
            sessions: [claudeSession("cached-claude-session", directory: fixture.directory)])
        let registry = try AgentProviderRegistry(providers: [claudeProvider])
        let store = AppStore(
            repository: SessionRepository(client: codexClient), preferencesURL: fixture.preferencesURL,
            demo: false, agentProviderRegistry: registry)

        await store.refresh()
        XCTAssertEqual(store.sessions.map(\.id), ["initial-codex-session"])
        let initialRefreshDate = try XCTUnwrap(store.lastRefreshed)

        store.receive(
            AppServerNotification(
                method: "thread/started",
                params: .object(["thread": codexThread("pre-switch-session", cwd: projectPath)])))
        XCTAssertTrue(store.sessions.contains { $0.id == "pre-switch-session" })

        store.selectAgent(.claudeCode)
        await waitForSessions(store, agent: .claudeCode, sessionIDs: ["cached-claude-session"])
        store.selectAgent(.codex)

        for _ in 0..<200 {
            if await codexClient.activeLoadCount() >= 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.isLoading, "The soft Codex refresh should be waiting for its empty response")
        store.receive(
            AppServerNotification(
                method: "thread/started",
                params: .object(["thread": codexThread("during-refresh-session", cwd: projectPath)])))
        await codexClient.releaseActiveLoad(1)

        for _ in 0..<200 {
            if !store.isLoading, store.warnings.contains(where: Self.isSoftEmptyWarning) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(
            Set(store.sessions.map(\.id)),
            Set(["initial-codex-session", "pre-switch-session", "during-refresh-session"]),
            "A soft empty response should keep the last snapshot and replay events received during refresh")
        XCTAssertEqual(store.lastRefreshed, initialRefreshDate)
        XCTAssertTrue(store.warnings.contains(where: Self.isSoftEmptyWarning))
        XCTAssertEqual(store.projects.first?.sessionCount, 3)

        store.selectAgent(.claudeCode)
        await waitForSessions(store, agent: .claudeCode, sessionIDs: ["cached-claude-session"])
        store.selectAgent(.codex)
        for _ in 0..<200 {
            if await codexClient.activeLoadCount() >= 3, !store.isLoading { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let loadCountAfterSecondSwitch = await codexClient.activeLoadCount()
        XCTAssertEqual(
            loadCountAfterSecondSwitch, 3,
            "The retained snapshot must remain stale so switching back requests Codex again")
        XCTAssertEqual(store.lastRefreshed, initialRefreshDate)
        XCTAssertEqual(store.projects.first?.sessionCount, 3)

        await store.refresh()
        let loadCountAfterManualRefresh = await codexClient.activeLoadCount()
        XCTAssertEqual(loadCountAfterManualRefresh, 4)
        XCTAssertTrue(store.sessions.isEmpty, "A manual refresh should accept a confirmed empty response")
        XCTAssertGreaterThan(try XCTUnwrap(store.lastRefreshed), initialRefreshDate)
        XCTAssertFalse(store.warnings.contains(where: Self.isSoftEmptyWarning))
        await store.shutdown()
    }

    @MainActor
    private func waitForSessions(
        _ store: AppStore, agent: AgentID, sessionIDs: [String],
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        for _ in 0..<200 {
            if store.selectedAgent == agent, !store.isLoading, store.lastRefreshed != nil,
                store.sessions.map(\.id) == sessionIDs
            {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail(
            "Timed out waiting for \(agent.displayName) sessions; current sessions: \(store.sessions.map(\.id))",
            file: file, line: line)
    }

    @MainActor
    private func assertCodexProjectCounts(
        _ store: AppStore, firstProjectPath: String, secondProjectPath: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let counts = Dictionary(uniqueKeysWithValues: store.projects.map { ($0.path, $0.sessionCount) })
        XCTAssertEqual(counts[firstProjectPath], 1, file: file, line: line)
        XCTAssertEqual(counts[secondProjectPath], 1, file: file, line: line)
    }

    private func allowScheduledAgentRefreshesToSettle() async {
        try? await Task.sleep(for: .milliseconds(100))
    }

    private static func isSoftEmptyWarning(_ warning: String) -> Bool {
        warning.localizedCaseInsensitiveContains("empty list") || warning.contains("空列表")
    }

    private func codexThread(_ id: String, cwd: String) -> JSONValue {
        .object([
            "id": .string(id), "cwd": .string(cwd), "createdAt": .number(1),
            "updatedAt": .number(2), "source": .string("cli"),
        ])
    }

    private func claudeSession(_ id: String, directory: URL) -> SessionRecord {
        SessionRecord(
            id: id, projectPath: directory.path, title: id,
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
            agentID: .claudeCode)
    }
}

private struct SnapshotCacheFixture {
    let directory: URL
    let preferencesURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AgentSessionSnapshotCacheTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        preferencesURL = directory.appendingPathComponent("preferences.json")
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private actor SnapshotCacheCodexClient: AppServerRequesting {
    private let activeResponses: [[JSONValue]]
    private let suspendedActiveLoadIndices: Set<Int>
    private var suspendedActiveLoads: [Int: CheckedContinuation<Void, Never>] = [:]
    private var activeLoads = 0

    init(
        threads: [JSONValue], subsequentActiveResponses: [[JSONValue]] = [],
        suspendedActiveLoadIndices: Set<Int> = []
    ) {
        activeResponses = [threads] + subsequentActiveResponses
        self.suspendedActiveLoadIndices = suspendedActiveLoadIndices
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        guard method == "thread/list" else {
            throw AppServerFailure(message: "Unexpected method: \(method)")
        }
        let archived = params["archived"] == .bool(true)
        if archived { return .object(["data": .array([]), "nextCursor": .null]) }
        let requestIndex = activeLoads
        activeLoads += 1
        if suspendedActiveLoadIndices.contains(requestIndex) {
            await withCheckedContinuation { continuation in
                suspendedActiveLoads[requestIndex] = continuation
            }
        }
        let responseIndex = min(requestIndex, activeResponses.count - 1)
        return .object(["data": .array(activeResponses[responseIndex]), "nextCursor": .null])
    }

    func activeLoadCount() -> Int { activeLoads }

    func releaseActiveLoad(_ index: Int) {
        suspendedActiveLoads.removeValue(forKey: index)?.resume()
    }
}

private actor SnapshotCacheClaudeProvider: AgentSessionProvider {
    nonisolated let descriptor = AgentDescriptor(
        id: .claudeCode, displayName: "Claude Code", symbol: "sparkle",
        capabilities: [.readSessions, .viewTranscript])
    private let sessions: [SessionRecord]
    private var loads = 0

    init(sessions: [SessionRecord]) { self.sessions = sessions }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        _ = showSubagents
        loads += 1
        return SessionSnapshot(sessions: sessions, source: "snapshot-cache-test")
    }

    func loadCount() -> Int { loads }

    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript {
        _ = (session, includeTools, limit)
        return Transcript(messages: [])
    }

    nonisolated func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        _ = session
        return nil
    }
}
