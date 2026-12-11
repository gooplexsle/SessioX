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
        XCTAssertTrue(store.requestOpenCodeProjectSessionDeletion(missingProject))

        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertEqual(confirmation.sessions.map(\.id), [active.id, archived.id])
        XCTAssertEqual(confirmation.missingOpenCodeProjectPath, ProjectPath.canonical(missingProject))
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

        XCTAssertFalse(store.requestOpenCodeProjectSessionDeletion(existingProject.path))
        XCTAssertFalse(store.requestOpenCodeProjectSessionDeletion(emptyProject))
        XCTAssertNil(store.pendingSessionDeletion)
    }

    @MainActor
    func testProjectRequestRejectsNonOpenCodeAgent() throws {
        let fixture = try ProjectDeletionFixture()
        defer { fixture.remove() }

        let missingProject = fixture.directory.appendingPathComponent("missing-project", isDirectory: true).path
        let session = fixture.session("claude", project: missingProject, agent: .claudeCode)
        let store = try fixture.store(agent: .claudeCode, sessions: [session])

        XCTAssertFalse(store.requestOpenCodeProjectSessionDeletion(missingProject))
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
        XCTAssertTrue(store.requestOpenCodeProjectSessionDeletion(projectDirectory.path))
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

        XCTAssertTrue(store.requestOpenCodeProjectSessionDeletion(missingProject))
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

        XCTAssertTrue(store.requestOpenCodeProjectSessionDeletion(missingProject))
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
        agent: AgentID, sessions: [SessionRecord], provider: OpenCodeProjectDeletionProvider? = nil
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
