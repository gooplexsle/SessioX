import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class AgentSwitchRefreshTests: XCTestCase {
    @MainActor
    func testSwitchingAwayFromCodexAndBackRestoresCodexSessionsAndProjectCounts() async throws {
        let fixture = try AgentSwitchFixture()
        defer { fixture.remove() }

        let firstProject = fixture.directory.appendingPathComponent("first-project", isDirectory: true)
        let secondProject = fixture.directory.appendingPathComponent("second-project", isDirectory: true)
        try FileManager.default.createDirectory(at: firstProject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondProject, withIntermediateDirectories: true)
        let firstProjectPath = ProjectPath.canonical(firstProject.path)
        let secondProjectPath = ProjectPath.canonical(secondProject.path)
        let codexIDs = ["codex-first", "codex-second"]
        let client = AgentSwitchCodexClient(threads: [
            codexThread(codexIDs[0], cwd: firstProjectPath),
            codexThread(codexIDs[1], cwd: secondProjectPath),
        ])
        let claudeProvider = AgentSwitchClaudeProvider(
            session: SessionRecord(
                id: "claude-only", projectPath: fixture.directory.path, title: "Claude session",
                createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
                agentID: .claudeCode))
        let registry = try AgentProviderRegistry(providers: [claudeProvider])
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL,
            demo: false, agentProviderRegistry: registry)

        await store.refresh()
        XCTAssertEqual(store.selectedAgent, .codex)
        XCTAssertEqual(store.sessions.map(\.id), codexIDs)
        assertCodexProjects(store, firstProjectPath: firstProjectPath, secondProjectPath: secondProjectPath)

        store.selectAgent(.claudeCode)
        await waitForRefresh(store, agent: .claudeCode, sessionIDs: ["claude-only"])
        XCTAssertEqual(store.agentSessions.map(\.id), ["claude-only"])

        store.selectAgent(.codex)
        await waitForRefresh(store, agent: .codex, sessionIDs: codexIDs)

        XCTAssertEqual(store.sessions.map(\.id), codexIDs)
        XCTAssertEqual(store.sessions.map(\.projectPath), [firstProjectPath, secondProjectPath])
        assertCodexProjects(store, firstProjectPath: firstProjectPath, secondProjectPath: secondProjectPath)
        await store.shutdown()
    }

    @MainActor
    private func waitForRefresh(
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
            "Timed out waiting for \(agent.displayName) refresh; sessions were \(store.sessions.map(\.id))",
            file: file, line: line)
    }

    @MainActor
    private func assertCodexProjects(
        _ store: AppStore, firstProjectPath: String, secondProjectPath: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let counts = Dictionary(uniqueKeysWithValues: store.projects.map { ($0.path, $0.sessionCount) })
        XCTAssertEqual(counts[firstProjectPath], 1, file: file, line: line)
        XCTAssertEqual(counts[secondProjectPath], 1, file: file, line: line)
    }

    private func codexThread(_ id: String, cwd: String) -> JSONValue {
        .object([
            "id": .string(id), "cwd": .string(cwd), "createdAt": .number(1),
            "updatedAt": .number(2), "source": .string("cli"),
        ])
    }
}

private struct AgentSwitchFixture {
    let directory: URL
    let preferencesURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AgentSwitchRefreshTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        preferencesURL = directory.appendingPathComponent("preferences.json")
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private actor AgentSwitchCodexClient: AppServerRequesting {
    private let threads: [JSONValue]

    init(threads: [JSONValue]) { self.threads = threads }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        guard method == "thread/list" else {
            throw AppServerFailure(message: "Unexpected method: \(method)")
        }
        let values = params["archived"] == .bool(true) ? [] : threads
        return .object(["data": .array(values), "nextCursor": .null])
    }
}

private actor AgentSwitchClaudeProvider: AgentSessionProvider {
    nonisolated let descriptor = AgentDescriptor(
        id: .claudeCode, displayName: "Claude Code", symbol: "sparkle",
        capabilities: [.readSessions, .viewTranscript])
    private let session: SessionRecord

    init(session: SessionRecord) { self.session = session }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        _ = showSubagents
        return SessionSnapshot(sessions: [session], source: "agent-switch-test")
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
