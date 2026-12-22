import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class OpenCodeProjectDeletionTests: XCTestCase {
    @MainActor
    func testProjectRequestIncludesActiveAndArchivedSessionsOutsideCurrentFilters() async throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let missingProject = fixture.directory.appendingPathComponent("missing-project", isDirectory: true).path
        let active = fixture.session("active", project: missingProject)
        let archived = fixture.session("archived", project: missingProject, archived: true)
        let otherProject = fixture.session("other", project: fixture.directory.appendingPathComponent("other").path)
        let otherAgent = fixture.session(
            "claude", project: missingProject, agent: .claudeCode)
        let provider = OpenCodeProjectDeletionProvider(sessions: [active, archived, otherProject])
        let store = try fixture.store(
            agent: .openCode, sessions: [active, archived, otherProject, otherAgent], provider: provider)
        store.navigation = .scope(.starred)
        store.search = "no matching session"

        XCTAssertTrue(store.visibleSessions.isEmpty)
        XCTAssertTrue(store.requestMissingProjectSessionDeletion(path: missingProject))

        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertEqual(confirmation.sessions.map(\.id), [active.id, archived.id])
        XCTAssertEqual(confirmation.missingProjectPath, ProjectPath.canonical(missingProject))
        XCTAssertFalse(confirmation.isBatch, "Project deletion should not depend on list visibility")
        await store.shutdown()
    }

    @MainActor
    func testProjectRequestRejectsExistingDirectoryAndEmptyScope() throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let existingProject = fixture.directory.appendingPathComponent("existing-project", isDirectory: true)
        try FileManager.default.createDirectory(at: existingProject, withIntermediateDirectories: true)
        let existingSession = fixture.session("existing", project: existingProject.path)
        let emptyProject = fixture.directory.appendingPathComponent("empty-project", isDirectory: true).path
        let store = try fixture.store(agent: .openCode, sessions: [existingSession])

        XCTAssertFalse(store.requestMissingProjectSessionDeletion(path: existingProject.path))
        XCTAssertFalse(store.requestMissingProjectSessionDeletion(path: emptyProject))
        XCTAssertNil(store.pendingSessionDeletion)
    }

    @MainActor
    func testClaudeProjectRequestRequiresForceDeletingProvider() throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let missingProject = fixture.directory.appendingPathComponent("missing-project", isDirectory: true).path
        let session = fixture.session("claude", project: missingProject, agent: .claudeCode)
        let store = try fixture.store(agent: .claudeCode, sessions: [session])

        XCTAssertFalse(store.requestMissingProjectSessionDeletion(path: missingProject))
        XCTAssertNil(store.pendingSessionDeletion)
    }

    @MainActor
    func testConfirmationRevalidatesMissingDirectoryBeforeDeleting() async throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let projectDirectory = fixture.directory.appendingPathComponent("missing-project", isDirectory: true)
        let session = fixture.session("session", project: projectDirectory.path)
        let provider = OpenCodeProjectDeletionProvider(sessions: [session])
        let store = try fixture.store(agent: .openCode, sessions: [session], provider: provider)
        XCTAssertTrue(store.requestMissingProjectSessionDeletion(path: projectDirectory.path))
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)

        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        await store.confirmSessionDeletion(confirmation)

        let deletedSessionIDs = await provider.deletedSessionIDs()
        XCTAssertTrue(deletedSessionIDs.isEmpty)
        XCTAssertEqual(store.sessions.map(\.id), [session.id])
        XCTAssertTrue(store.errorMessage?.contains("未执行删除") == true)
        XCTAssertNil(store.pendingSessionDeletion)
        await store.shutdown()
    }

    @MainActor
    func testProjectDeletionUsesProviderForActiveAndArchivedSessionsAndUpdatesSelection() async throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let missingProject = fixture.directory.appendingPathComponent("missing-project", isDirectory: true).path
        let active = fixture.session("active", project: missingProject)
        let archived = fixture.session("archived", project: missingProject, archived: true)
        let survivor = fixture.session("survivor", project: fixture.directory.appendingPathComponent("survivor").path)
        let provider = OpenCodeProjectDeletionProvider(sessions: [active, archived, survivor])
        let store = try fixture.store(agent: .openCode, sessions: [active, archived, survivor], provider: provider)
        store.navigate(.project(ProjectPath.canonical(missingProject)))
        store.selectedSessionID = active.id
        store.transcript = Transcript(messages: [SessionMessage(id: "message", role: .assistant, text: "fixture")])

        XCTAssertTrue(store.requestMissingProjectSessionDeletion(path: missingProject))
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        await store.confirmSessionDeletion(confirmation)

        let deletedSessionIDs = await provider.deletedSessionIDs()
        XCTAssertEqual(deletedSessionIDs, [active.id, archived.id])
        XCTAssertEqual(Set(store.sessions.map(\.id)), [survivor.id])
        XCTAssertNil(store.selectedProject)
        XCTAssertEqual(store.selectedSessionID, survivor.id)
        XCTAssertTrue(store.transcript.messages.isEmpty)
        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertNil(store.errorMessage)
        await store.shutdown()
    }

    @MainActor
    func testProjectDeletionKeepsFailedSessionAndReportsPartialFailure() async throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let missingProject = fixture.directory.appendingPathComponent("missing-project", isDirectory: true).path
        let successful = fixture.session("successful", project: missingProject)
        let failed = fixture.session("failed", project: missingProject, archived: true)
        let provider = OpenCodeProjectDeletionProvider(sessions: [successful, failed], failingIDs: [failed.id])
        let store = try fixture.store(agent: .openCode, sessions: [successful, failed], provider: provider)

        XCTAssertTrue(store.requestMissingProjectSessionDeletion(path: missingProject))
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        await store.confirmSessionDeletion(confirmation)

        let deletedSessionIDs = await provider.deletedSessionIDs()
        XCTAssertEqual(deletedSessionIDs, [successful.id])
        XCTAssertEqual(store.sessions.map(\.id), [failed.id])
        XCTAssertTrue(store.errorMessage?.contains("1 项删除失败") == true)
        XCTAssertTrue(store.errorMessage?.contains(failed.id) == true)
        XCTAssertNil(store.pendingSessionDeletion)
        await store.shutdown()
    }
    @MainActor
    func testClaudeMissingProjectDeletionRemovesActiveAndArchivedSessionsAndProject() async throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let missingProject = fixture.directory.appendingPathComponent("missing-claude-project", isDirectory: true).path
        let active = fixture.session("claude-active", project: missingProject, agent: .claudeCode)
        let archived = fixture.session(
            "claude-archived", project: missingProject, archived: true, agent: .claudeCode)
        let survivor = fixture.session(
            "claude-survivor", project: fixture.directory.appendingPathComponent("other-project").path,
            agent: .claudeCode)
        let provider = ClaudeProjectDeletionProvider(sessions: [active, archived, survivor])
        let store = try fixture.store(
            agent: .claudeCode, sessions: [active, archived, survivor], provider: provider)
        store.navigate(.project(ProjectPath.canonical(missingProject)))

        XCTAssertTrue(store.requestMissingProjectSessionDeletion(path: missingProject))
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertEqual(confirmation.missingProjectAgent, .claudeCode)
        XCTAssertEqual(confirmation.sessions.map(\.id), [active.id, archived.id])
        let confirmationMessage = ContentView(store: store).deletionConfirmationMessage(confirmation)
        XCTAssertTrue(confirmationMessage.contains("整个关联目录"))
        XCTAssertTrue(confirmationMessage.contains("未识别文件和子目录"))
        XCTAssertTrue(confirmationMessage.contains("macOS 废纸篓"))
        await store.confirmSessionDeletion(confirmation)

        let calls = await provider.deletionCalls()
        XCTAssertEqual(calls, ["forceDelete:\(active.id)", "forceDelete:\(archived.id)"])
        XCTAssertEqual(store.sessions.map(\.id), [survivor.id])
        XCTAssertNil(store.selectedProject)
        XCTAssertFalse(
            store.projects.contains {
                ProjectPath.canonical($0.path) == ProjectPath.canonical(missingProject)
            })
        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertNil(store.errorMessage)
        await store.shutdown()
    }

    @MainActor
    func testClaudeMissingProjectForceFailureKeepsSessionAndProject() async throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let missingProject = fixture.directory.appendingPathComponent("missing-claude-project", isDirectory: true).path
        let active = fixture.session("claude-active", project: missingProject, agent: .claudeCode)
        let archived = fixture.session(
            "claude-archived", project: missingProject, archived: true, agent: .claudeCode)
        let provider = ClaudeProjectDeletionProvider(
            sessions: [active, archived], failingForceIDs: [archived.id])
        let store = try fixture.store(
            agent: .claudeCode, sessions: [active, archived], provider: provider)
        store.navigate(.project(ProjectPath.canonical(missingProject)))

        XCTAssertTrue(store.requestMissingProjectSessionDeletion(path: missingProject))
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        await store.confirmSessionDeletion(confirmation)

        let calls = await provider.deletionCalls()
        XCTAssertEqual(calls, ["forceDelete:\(active.id)", "forceDelete:\(archived.id)"])
        XCTAssertEqual(store.sessions.map(\.id), [archived.id])
        XCTAssertEqual(store.selectedProject, ProjectPath.canonical(missingProject))
        XCTAssertTrue(
            store.projects.contains {
                ProjectPath.canonical($0.path) == ProjectPath.canonical(missingProject)
            })
        XCTAssertTrue(store.errorMessage?.contains("1 项失败") == true)
        await store.shutdown()
    }
}

@MainActor
private struct ProjectDeletionFixture {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenCodeProjectDeletionTest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func store(
        agent: AgentID, sessions: [SessionRecord], provider: (any AgentSessionProvider)? = nil
    ) throws -> AppStore {
        var preferences = AppPreferences()
        preferences.selectedAgent = agent
        let preferencesURL = directory.appendingPathComponent("preferences-\(agent.rawValue).json")
        try PreferencesFile(url: preferencesURL).save(preferences)
        let registeredProvider = provider ?? OpenCodeProjectDeletionProvider(sessions: sessions)
        let registry = try AgentProviderRegistry(providers: [registeredProvider])
        let store = AppStore(
            preferencesURL: preferencesURL, demo: false, agentProviderRegistry: registry)
        store.sessions = sessions
        return store
    }

    func session(
        _ id: String, project: String, archived: Bool = false, agent: AgentID = .openCode
    ) -> SessionRecord {
        SessionRecord(
            id: id, projectPath: project, title: id,
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
            isArchived: archived, agentID: agent)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private actor ClaudeProjectDeletionProvider: ForceDeletingAgentSessionProvider {
    nonisolated let descriptor = AgentDescriptor(
        id: .claudeCode, displayName: "Claude Code", symbol: "sparkle",
        capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete])
    private var sessions: [SessionRecord]
    private let failingForceIDs: Set<String>
    private var calls: [String] = []

    init(sessions: [SessionRecord], failingForceIDs: Set<String> = []) {
        self.sessions = sessions
        self.failingForceIDs = failingForceIDs
    }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        SessionSnapshot(
            sessions: showSubagents ? sessions : sessions.filter { !$0.isSubagent },
            source: "Claude project deletion fixture")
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

    func deleteSession(_ session: SessionRecord) async throws {
        calls.append("delete:\(session.id)")
        remove(session)
    }

    func forceDeleteSession(_ session: SessionRecord) async throws {
        calls.append("forceDelete:\(session.id)")
        guard !failingForceIDs.contains(session.id) else {
            throw AgentSessionFailure(message: "Fixture rejected force deletion")
        }
        remove(session)
    }

    func deletionCalls() -> [String] { calls }

    private func remove(_ session: SessionRecord) {
        sessions.removeAll { $0.id == session.id && $0.projectPath == session.projectPath }
    }
}

private actor OpenCodeProjectDeletionProvider: AgentSessionProvider {
    nonisolated let descriptor = AgentDescriptor(
        id: .openCode, displayName: "OpenCode", symbol: "curlybraces",
        capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete, .toolMessages])
    private var sessions: [SessionRecord]
    private let failingIDs: Set<String>
    private var deletedIDs: [String] = []

    init(sessions: [SessionRecord], failingIDs: Set<String> = []) {
        self.sessions = sessions
        self.failingIDs = failingIDs
    }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        let result = showSubagents ? sessions : sessions.filter { !$0.isSubagent }
        return SessionSnapshot(sessions: result, source: "OpenCode project deletion fixture")
    }

    func deleteSession(_ session: SessionRecord) async throws {
        guard session.agentID == .openCode,
            sessions.contains(where: { $0.id == session.id && $0.projectPath == session.projectPath })
        else { throw AgentSessionFailure(message: "Fixture session is missing") }
        if failingIDs.contains(session.id) {
            throw AgentSessionFailure(message: "Fixture rejected deletion")
        }
        deletedIDs.append(session.id)
        sessions.removeAll { $0.id == session.id }
    }

    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript {
        _ = (session, includeTools, limit)
        return Transcript(messages: [])
    }

    nonisolated func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        guard session.agentID == .openCode else { return nil }
        return AgentResumeCommand(
            executable: "opencode", arguments: ["--session", session.id], workingDirectory: session.projectPath)
    }

    func deletedSessionIDs() -> [String] { deletedIDs }
}
