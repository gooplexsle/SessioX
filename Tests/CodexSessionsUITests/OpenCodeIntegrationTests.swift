import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class OpenCodeIntegrationTests: XCTestCase {
    func testRuntimeStatusHelpIsSpecificToEachAgent() {
        let codexHelp = SessionDetailView.runtimeStatusHelp(for: .codex)
        let claudeHelp = SessionDetailView.runtimeStatusHelp(for: .claudeCode)
        let openCodeHelp = SessionDetailView.runtimeStatusHelp(for: .openCode)

        XCTAssertEqual(
            codexHelp,
            L10n.string(
                "状态仅代表本应用连接的 Codex App Server。Ghostty 等外部终端中的会话是否正在运行，当前无法判断；未载入不代表已停止。"))
        XCTAssertEqual(
            claudeHelp,
            L10n.string("SessioX 没有 Claude Code 进程运行状态来源，因此无法判断该会话是否仍在运行；未载入不代表已停止。"))
        XCTAssertEqual(
            openCodeHelp,
            L10n.string("OpenCode 本地会话数据库只记录历史，无法据此判断其他终端或进程中的会话是否仍在运行；未载入不代表已停止。"))
        XCTAssertFalse(openCodeHelp.contains("Codex App Server"))
        XCTAssertNotEqual(codexHelp, claudeHelp)
        XCTAssertNotEqual(claudeHelp, openCodeHelp)
    }

    @MainActor
    func testExportUsesOpenCodeAsAssistantRole() {
        let session = SessionRecord(
            id: "open-code-export", projectPath: "/tmp/opencode-export", title: "OpenCode conversation",
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2), agentID: .openCode)
        let transcript = Transcript(messages: [
            SessionMessage(id: "user", role: .user, text: "Question"),
            SessionMessage(id: "assistant", role: .assistant, text: "Answer"),
        ])

        let markdown = AppStore.exportedTranscriptMarkdown(session: session, transcript: transcript)

        XCTAssertTrue(markdown.contains("## OpenCode\n\nAnswer"))
        XCTAssertFalse(markdown.contains("## Codex\n\nAnswer"))
    }

    @MainActor
    func testDeletionConfirmationAndHelpDescribeOpenCodePermanentDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenCodeIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var preferences = AppPreferences()
        preferences.selectedAgent = .openCode
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        try PreferencesFile(url: preferencesURL).save(preferences)
        let provider = OpenCodeSessionProvider(
            databaseURL: directory.appendingPathComponent("opencode.db"),
            archiveMetadataURL: directory.appendingPathComponent("OpenCodeArchive.json"))
        let registry = try AgentProviderRegistry(providers: [provider])
        let store = AppStore(
            repository: SessionRepository(client: MutationClient([])), preferencesURL: preferencesURL,
            demo: false, agentProviderRegistry: registry)
        let first = SessionRecord(
            id: "first", projectPath: directory.appendingPathComponent("project-a").path, title: "First session",
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2), agentID: .openCode)
        let second = SessionRecord(
            id: "second", projectPath: directory.appendingPathComponent("project-b").path, title: "Second session",
            createdAt: Date(timeIntervalSince1970: 3), updatedAt: Date(timeIntervalSince1970: 4), agentID: .openCode)
        store.sessions = [first, second]
        store.requestSessionDeletion(first)

        let content = ContentView(store: store)
        XCTAssertTrue(content.alertTitle.contains("OpenCode"))
        let singleMessage = content.deletionConfirmationMessage(try XCTUnwrap(store.pendingSessionDeletion))
        XCTAssertTrue(singleMessage.contains("OpenCode"))
        XCTAssertTrue(singleMessage.contains("子会话"))
        XCTAssertTrue(singleMessage.contains("无法撤销"))
        XCTAssertFalse(singleMessage.contains("废纸篓"))

        let batchConfirmation = SessionDeletionRequest(
            sessions: [first, second], connectionID: UUID(), isBatch: true)
        let batchMessage = content.deletionConfirmationMessage(batchConfirmation)
        XCTAssertTrue(batchMessage.contains("OpenCode"))
        XCTAssertTrue(batchMessage.contains("多个项目"))
        XCTAssertTrue(batchMessage.contains("子会话"))
        XCTAssertFalse(batchMessage.contains("废纸篓"))

        let list = SessionListView(store: store)
        XCTAssertTrue(list.batchDeletionHelp.contains("OpenCode"))
        XCTAssertTrue(list.batchDeletionHelp.contains("子会话"))
        XCTAssertFalse(list.batchDeletionHelp.contains("废纸篓"))
        let detailHelp = SessionDetailView.deletionHelp(for: .openCode, isBatchSelecting: false)
        XCTAssertTrue(detailHelp.contains("OpenCode"))
        XCTAssertTrue(detailHelp.contains("子会话"))
        XCTAssertFalse(detailHelp.contains("废纸篓"))

        XCTAssertEqual(
            SessionDetailView.archiveHelp(for: .openCode, isArchived: false),
            L10n.string(
                "OpenCode 归档只在 SessioX 本地 metadata 中记录此会话；不会更改 OpenCode 数据，也不会自动归档子会话。"))
        XCTAssertEqual(
            SessionDetailView.archiveHelp(for: .openCode, isArchived: true),
            L10n.string(
                "OpenCode 取消归档只更新 SessioX 本地 metadata 中此会话的记录；不会更改 OpenCode 数据，也不会自动取消子会话的归档。"))
        XCTAssertEqual(
            SessionListView.openCodeArchiveHelp(for: .openCode, isArchived: false),
            L10n.string(
                "OpenCode 归档只在 SessioX 本地 metadata 中记录此会话；不会更改 OpenCode 数据，也不会自动归档子会话。"))
        XCTAssertEqual(
            SessionListView.openCodeBatchArchiveHelp(for: .openCode, unarchiving: false),
            L10n.string(
                "OpenCode 归档只在 SessioX 本地 metadata 中逐个记录所选会话；不会更改 OpenCode 数据，也不会影响未选会话或未选子会话。"))
        XCTAssertEqual(
            SessionListView.openCodeBatchArchiveHelp(for: .openCode, unarchiving: true),
            L10n.string(
                "OpenCode 取消归档只更新 SessioX 本地 metadata 中所选会话的记录；不会更改 OpenCode 数据，也不会影响未选会话或未选子会话。"))
    }
}
