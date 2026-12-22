import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class ClaudeCodeSessionManagementTests: XCTestCase {
    @MainActor
    func testSingleSessionArchiveAndUnarchiveUseClaudeProvider() async throws {
        let fixture = try ClaudeManagementFixture()
        defer { fixture.remove() }
        try fixture.writeSession("single", timestamp: 100, title: "A Claude session")
        let (store, provider) = try fixture.makeStore()

        await store.refresh()

        let session = try XCTUnwrap(store.sessions.first)
        XCTAssertEqual(session.agentID, .claudeCode)
        await store.setSessionArchived(session, archived: true)

        XCTAssertEqual(store.sessions.first { $0.id == session.id }?.isArchived, true)
        var mutationCalls = await provider.mutationCalls()
        XCTAssertEqual(mutationCalls, ["archive:single"])
        XCTAssertNil(store.errorMessage)

        let archived = try XCTUnwrap(store.sessions.first { $0.id == session.id })
        await store.setSessionArchived(archived, archived: false)

        XCTAssertEqual(store.sessions.first { $0.id == session.id }?.isArchived, false)
        mutationCalls = await provider.mutationCalls()
        XCTAssertEqual(mutationCalls, ["archive:single", "unarchive:single"])
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isMutatingSession)
    }

    @MainActor
    func testBatchSelectionAndArchiveRefreshClaudeSessions() async throws {
        let fixture = try ClaudeManagementFixture()
        defer { fixture.remove() }
        try fixture.writeSession("first", timestamp: 100, title: "First")
        try fixture.writeSession("second", timestamp: 200, title: "Second")
        try fixture.writeSession("third", timestamp: 300, title: "Third")
        let (store, provider) = try fixture.makeStore()

        await store.refresh()
        store.toggleBatchSelectionMode()
        XCTAssertTrue(store.isBatchSelecting)
        store.selectAllVisibleSessions()
        XCTAssertEqual(store.batchSelectedSessionIDs, Set(["first", "second", "third"]))
        store.invertBatchSelection()
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        store.selectAllVisibleSessions()

        await store.setBatchSessionsArchived(archived: true)

        XCTAssertEqual(Set(store.sessions.filter(\.isArchived).map(\.id)), Set(["first", "second", "third"]))
        let mutationCalls = await provider.mutationCalls()
        XCTAssertEqual(Set(mutationCalls), Set(["archive:first", "archive:second", "archive:third"]))
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isMutatingSession)
    }

    @MainActor
    func testBatchDeleteConfirmsThenContinuesAfterClaudeProviderFailure() async throws {
        let fixture = try ClaudeManagementFixture()
        defer { fixture.remove() }
        try fixture.writeSession("a-delete", timestamp: 100, title: "Delete this")
        try fixture.writeSession("z-fail", timestamp: 200, title: "Keep this")
        let (store, provider) = try fixture.makeStore(failingDeleteIDs: ["z-fail"])

        await store.refresh()
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()

        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertTrue(confirmation.isBatch)
        XCTAssertEqual(confirmation.sessions.map(\.id), ["z-fail", "a-delete"])
        var mutationCalls = await provider.mutationCalls()
        XCTAssertTrue(mutationCalls.isEmpty)

        await store.confirmSessionDeletion(confirmation)

        mutationCalls = await provider.mutationCalls()
        XCTAssertEqual(mutationCalls, ["delete:z-fail", "delete:a-delete"])
        XCTAssertEqual(store.sessions.map(\.id), ["z-fail"])
        XCTAssertTrue(store.errorMessage?.contains("删除失败") == true)
        XCTAssertTrue(store.errorMessage?.contains("合成删除失败") == true)
        XCTAssertFalse(store.isDeletingSession)
        XCTAssertFalse(store.isMutatingSession)
        XCTAssertTrue(store.canDeleteSession)
        XCTAssertNil(store.pendingSessionDeletion)
    }

    @MainActor
    func testUnknownClaudeSidecarOffersSeparateForceConfirmationAndCancelKeepsSession() async throws {
        let fixture = try ClaudeManagementFixture()
        defer { fixture.remove() }
        try fixture.writeSession("unknown-sidecar", timestamp: 100, title: "Keep unless confirmed")
        let (store, provider) = try fixture.makeStore(unknownSidecarIDs: ["unknown-sidecar"])
        await store.refresh()
        let session = try XCTUnwrap(store.sessions.first)
        store.requestSessionDeletion(session)
        let firstConfirmation = try XCTUnwrap(store.pendingSessionDeletion)
        await store.confirmSessionDeletion(firstConfirmation)

        let calls = await provider.mutationCalls()
        XCTAssertEqual(calls, ["delete:unknown-sidecar"])
        XCTAssertEqual(store.sessions.map(\.id), ["unknown-sidecar"])
        _ = try XCTUnwrap(store.pendingClaudeForceDeletion)
        XCTAssertNil(store.pendingSessionDeletion)

        store.dismissAlert()

        XCTAssertNil(store.pendingClaudeForceDeletion)
        XCTAssertEqual(store.sessions.map(\.id), ["unknown-sidecar"])
        let callsAfterDismiss = await provider.mutationCalls()
        XCTAssertEqual(callsAfterDismiss, ["delete:unknown-sidecar"])
    }

    @MainActor
    func testDeletionDiagnosticsCaptureUnknownSidecarFlowWithoutSessionData() async throws {
        let fixture = try ClaudeManagementFixture()
        defer { fixture.remove() }
        let sessionID = "diagnostic-private-session"
        try fixture.writeSession(sessionID, timestamp: 100, title: "Private transcript text")
        let log = DiagnosticLog(directoryURL: fixture.root.appendingPathComponent("diagnostics", isDirectory: true))
        let (store, _) = try fixture.makeStore(unknownSidecarIDs: [sessionID], diagnosticLog: log)

        await store.refresh()
        store.requestSessionDeletion(try XCTUnwrap(store.sessions.first))
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
        _ = try XCTUnwrap(store.pendingClaudeForceDeletion)

        let output = fixture.root.appendingPathComponent("diagnostics-export.jsonl")
        try await log.exportSnapshot(to: output)
        let data = try Data(contentsOf: output)
        let serialized = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(serialized.contains("session.delete.request.start"))
        XCTAssertTrue(serialized.contains("session.delete.provider.start"))
        XCTAssertTrue(serialized.contains("session.delete.force_confirmation.required"))
        XCTAssertTrue(serialized.contains("session_id_token"))
        XCTAssertFalse(serialized.contains(sessionID))
        XCTAssertFalse(serialized.contains(fixture.projectDirectory.path))
        XCTAssertFalse(serialized.contains("Private transcript text"))
    }

    @MainActor
    func testConfirmedClaudeForceDeletionUsesSeparateProviderCapability() async throws {
        let fixture = try ClaudeManagementFixture()
        defer { fixture.remove() }
        try fixture.writeSession("force-delete", timestamp: 100, title: "Remove after confirmation")
        let (store, provider) = try fixture.makeStore(unknownSidecarIDs: ["force-delete"])
        await store.refresh()
        store.requestSessionDeletion(try XCTUnwrap(store.sessions.first))
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
        let forceConfirmation = try XCTUnwrap(store.pendingClaudeForceDeletion)
        let message = ContentView(store: store).claudeForceDeletionConfirmationMessage(forceConfirmation)
        XCTAssertTrue(message.contains("整个关联目录"))
        XCTAssertTrue(message.contains("未识别的文件及子目录"))
        XCTAssertTrue(message.contains("废纸篓"))

        await store.confirmClaudeForceDeletion(forceConfirmation)

        XCTAssertNil(store.pendingClaudeForceDeletion)
        XCTAssertFalse(store.sessions.contains { $0.id == "force-delete" })
        let mutationCalls = await provider.mutationCalls()
        XCTAssertEqual(mutationCalls, ["delete:force-delete", "forceDelete:force-delete"])
        XCTAssertEqual(store.toast, "会话已移入废纸篓")
    }

    @MainActor
    func testClaudeForceDeletionConfirmationSurvivesAlertPresentationDismissal() async throws {
        let fixture = try ClaudeManagementFixture()
        defer { fixture.remove() }
        try fixture.writeSession("force-after-dismiss", timestamp: 100, title: "Remove after dismissal")
        let (store, provider) = try fixture.makeStore(unknownSidecarIDs: ["force-after-dismiss"])

        await store.refresh()
        store.requestSessionDeletion(try XCTUnwrap(store.sessions.first))
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
        let forceConfirmation = try XCTUnwrap(store.pendingClaudeForceDeletion)
        XCTAssertEqual(store.sessions.map(\.id), ["force-after-dismiss"])
        var mutationCalls = await provider.mutationCalls()
        XCTAssertEqual(mutationCalls, ["delete:force-after-dismiss"])

        store.dismissAlertPresentation()
        XCTAssertEqual(store.sessions.map(\.id), ["force-after-dismiss"])

        await store.confirmClaudeForceDeletion(forceConfirmation)

        XCTAssertNil(store.pendingClaudeForceDeletion)
        XCTAssertFalse(store.sessions.contains { $0.id == "force-after-dismiss" })
        mutationCalls = await provider.mutationCalls()
        XCTAssertEqual(mutationCalls, ["delete:force-after-dismiss", "forceDelete:force-after-dismiss"])
    }
}

private actor ClaudeManagementTestProvider: ForceDeletingAgentSessionProvider {
    nonisolated let descriptor = AgentDescriptor(
        id: .claudeCode, displayName: "Claude Code", symbol: "sparkle",
        capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete])

    private let provider: ClaudeCodeSessionProvider
    private let transcriptDirectory: URL
    private let failingDeleteIDs: Set<String>
    private let unknownSidecarIDs: Set<String>
    private var calls: [String] = []

    init(
        configDirectory: URL,
        archiveMetadataURL: URL,
        transcriptDirectory: URL,
        failingDeleteIDs: Set<String>,
        unknownSidecarIDs: Set<String>
    ) {
        provider = ClaudeCodeSessionProvider(
            configDirectory: configDirectory, archiveMetadataURL: archiveMetadataURL)
        self.transcriptDirectory = transcriptDirectory
        self.failingDeleteIDs = failingDeleteIDs
        self.unknownSidecarIDs = unknownSidecarIDs
    }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        try await provider.loadSessions(showSubagents: showSubagents)
    }

    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript {
        try await provider.loadTranscript(for: session, includeTools: includeTools, limit: limit)
    }

    nonisolated func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        guard session.agentID == .claudeCode else { return nil }
        return AgentResumeCommand(
            executable: "claude", arguments: ["--resume", session.id], workingDirectory: session.projectPath)
    }

    func archiveSession(_ session: SessionRecord) async throws {
        calls.append("archive:\(session.id)")
        try await provider.archiveSession(session)
    }

    func unarchiveSession(_ session: SessionRecord) async throws {
        calls.append("unarchive:\(session.id)")
        try await provider.unarchiveSession(session)
    }

    func deleteSession(_ session: SessionRecord) async throws {
        calls.append("delete:\(session.id)")
        if failingDeleteIDs.contains(session.id) {
            throw AgentSessionFailure(message: "合成删除失败")
        }
        if unknownSidecarIDs.contains(session.id) {
            throw ClaudeCodeSessionProvider.DeletionError.unknownSidecarContents
        }
        let transcriptURL = transcriptDirectory.appendingPathComponent(session.id).appendingPathExtension("jsonl")
        try FileManager.default.removeItem(at: transcriptURL)
    }

    func forceDeleteSession(_ session: SessionRecord) async throws {
        calls.append("forceDelete:\(session.id)")
        let transcriptURL = transcriptDirectory.appendingPathComponent(session.id).appendingPathExtension("jsonl")
        try FileManager.default.removeItem(at: transcriptURL)
    }

    func mutationCalls() -> [String] { calls }
}

private struct ClaudeManagementFixture {
    let root: URL
    let configDirectory: URL
    let transcriptDirectory: URL
    let projectDirectory: URL
    let preferencesURL: URL
    let archiveMetadataURL: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeCodeSessionManagementTests-\(UUID().uuidString)", isDirectory: true)
        configDirectory = root.appendingPathComponent("claude-config", isDirectory: true)
        transcriptDirectory = configDirectory.appendingPathComponent("projects/fixture-project", isDirectory: true)
        projectDirectory = root.appendingPathComponent("sample-project", isDirectory: true)
        preferencesURL = root.appendingPathComponent("preferences.json")
        archiveMetadataURL = root.appendingPathComponent("archive/claude.json")
        try FileManager.default.createDirectory(at: transcriptDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
    }

    func writeSession(_ id: String, timestamp: TimeInterval, title: String) throws {
        let entry: [String: Any] = [
            "uuid": "message-\(id)",
            "type": "user",
            "timestamp": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: timestamp)),
            "cwd": projectDirectory.path,
            "message": ["role": "user", "content": title],
        ]
        let data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
        let url = transcriptDirectory.appendingPathComponent(id).appendingPathExtension("jsonl")
        try (data + Data([0x0A])).write(to: url, options: .atomic)
    }

    @MainActor
    func makeStore(
        failingDeleteIDs: Set<String> = [], unknownSidecarIDs: Set<String> = [], diagnosticLog: DiagnosticLog? = nil
    ) throws -> (AppStore, ClaudeManagementTestProvider) {
        var preferences = AppPreferences()
        preferences.selectedAgent = .claudeCode
        preferences.selectedProject = projectDirectory.path
        try PreferencesFile(url: preferencesURL).save(preferences)
        let provider = ClaudeManagementTestProvider(
            configDirectory: configDirectory,
            archiveMetadataURL: archiveMetadataURL,
            transcriptDirectory: transcriptDirectory,
            failingDeleteIDs: failingDeleteIDs,
            unknownSidecarIDs: unknownSidecarIDs)
        let registry = try AgentProviderRegistry(providers: [provider])
        let store = AppStore(
            preferencesURL: preferencesURL, demo: false, diagnosticLog: diagnosticLog, agentProviderRegistry: registry)
        return (store, provider)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
