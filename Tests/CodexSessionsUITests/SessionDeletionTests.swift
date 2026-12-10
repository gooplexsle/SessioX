import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class SessionDeletionTests: XCTestCase {
    @MainActor
    func testCancelDoesNotSendRequestOrChangeSessionData() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let client = DeletionClient([])
        let store = fixture.store(client)
        let record = session("keep")
        store.sessions = [record]
        store.selectedSessionID = record.id
        store.preferences.favoriteSessions = [record.id]
        store.transcript = Transcript(messages: [message("visible")])

        store.requestSessionDeletion(record)
        XCTAssertEqual(store.pendingSessionDeletion?.session.id, record.id)
        store.dismissAlert()

        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertEqual(store.sessions, [record])
        XCTAssertEqual(store.selectedSessionID, record.id)
        XCTAssertEqual(store.preferences.favoriteSessions, [record.id])
        XCTAssertEqual(store.transcript.messages.map(\.id), ["visible"])
        XCTAssertFalse(store.isDeletingSession)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.preferencesURL.path))
    }

    @MainActor
    func testConfirmationDeletesCapturedSessionAfterSelectionChanges() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let target = session("target")
        let other = session("other")
        let client = DeletionClient([
            .success("thread/delete", .object([:])),
            .success("thread/list", threads([other])),
            .success("thread/list", threads([])),
        ])
        let store = fixture.store(client)
        store.sessions = [target, other]
        store.selectedSessionID = target.id
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        store.selectedSessionID = other.id

        await store.confirmSessionDeletion(confirmation)

        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(calls.first?.params, .object(["threadId": .string(target.id)]))
        XCTAssertEqual(store.sessions.map(\.id), [other.id])
        XCTAssertEqual(store.selectedSessionID, other.id)
        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isDeletingSession)
    }

    @MainActor
    func testOfficialDeleteFailurePreservesHistoryFavoritesAndCachedPage() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let record = session("busy")
        let client = DeletionClient([
            .success("thread/items/list", history(["visible"], cursor: "older")),
            .failure("thread/delete", AppServerFailure(code: -32600, message: "Thread has a live internal worker")),
        ])
        let store = fixture.store(client)
        store.sessions = [record]
        store.selectedSessionID = record.id
        store.preferences.favoriteSessions = [record.id]
        store.preferences.favoriteProjects = [record.projectPath]
        await store.loadTranscript()
        store.requestSessionDeletion(record)

        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

        XCTAssertEqual(store.sessions, [record])
        XCTAssertEqual(store.selectedSessionID, record.id)
        XCTAssertEqual(store.preferences.favoriteSessions, [record.id])
        XCTAssertEqual(store.preferences.favoriteProjects, [record.projectPath])
        XCTAssertEqual(store.transcript.messages.map(\.id), ["visible"])
        XCTAssertTrue(store.canLoadEarlierMessages)
        XCTAssertTrue(store.errorMessage?.contains("Thread has a live internal worker") == true)
        XCTAssertFalse(store.isDeletingSession)
        XCTAssertTrue(store.canDeleteSession)
        await store.loadTranscript()
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/items/list", "thread/delete"])
        XCTAssertEqual(store.transcript.messages.map(\.id), ["visible"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.preferencesURL.path))
    }

    @MainActor
    func testUncertainDeletionResultPreservesDataAndRequestsRefreshWithoutRetry() async throws {
        let uncertainResponses: [DeletionClient.Step] = [
            .failure("thread/delete", AppServerFailure(message: "Connection closed before reply")),
            .success("thread/delete", .null),
        ]
        for response in uncertainResponses {
            let fixture = try DeletionFixture()
            defer { fixture.remove() }
            let client = DeletionClient([response])
            let store = fixture.store(client)
            let record = session("unconfirmed")
            store.sessions = [record]
            store.selectedSessionID = record.id
            store.preferences.favoriteSessions = [record.id]
            store.transcript = Transcript(messages: [message("visible")])
            store.requestSessionDeletion(record)

            await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

            XCTAssertEqual(store.sessions, [record])
            XCTAssertEqual(store.selectedSessionID, record.id)
            XCTAssertEqual(store.preferences.favoriteSessions, [record.id])
            XCTAssertEqual(store.transcript.messages.map(\.id), ["visible"])
            XCTAssertTrue(store.errorMessage?.contains("无法确认删除结果") == true)
            XCTAssertTrue(store.errorMessage?.contains("先刷新") == true)
            XCTAssertFalse(store.errorMessage?.contains("删除会话失败") == true)
            XCTAssertNil(store.toast)
            XCTAssertFalse(store.isDeletingSession)
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), ["thread/delete"])
        }
    }

    @MainActor
    func testSuccessRefreshRemovesDescendantsAndInvalidatesCachedHistory() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let root = session("root", project: "deleted-project")
        let child = session("child", project: "deleted-project", subagent: true)
        let survivor = session("survivor", project: "remaining-project")
        let client = DeletionClient([
            .success("thread/items/list", history(["survivor-before-delete"])),
            .success("thread/items/list", history(["root-visible"], cursor: "root-older")),
            .success("thread/delete", .object([:])),
            .success("thread/list", threads([survivor])),
            .success("thread/list", threads([])),
            .success("thread/items/list", history(["survivor-after-delete"])),
        ])
        let store = fixture.store(client)
        store.preferences.showSubagents = true
        store.sessions = [root, child, survivor]
        store.preferences.favoriteSessions = [root.id, child.id, survivor.id, "unseen-favorite"]
        store.preferences.favoriteProjects = [root.projectPath, survivor.projectPath]
        store.selectedSessionID = survivor.id
        await store.loadTranscript()
        store.navigation = .project(root.projectPath)
        store.selectedSessionID = root.id
        await store.loadTranscript()
        store.requestSessionDeletion(root)

        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

        XCTAssertEqual(store.sessions.map(\.id), [survivor.id])
        XCTAssertEqual(Set(store.projects.map(\.path)), [root.projectPath, survivor.projectPath])
        XCTAssertEqual(store.projects.first { $0.path == root.projectPath }?.sessionCount, 0)
        XCTAssertEqual(store.preferences.favoriteSessions, [survivor.id, "unseen-favorite"])
        XCTAssertEqual(store.preferences.favoriteProjects, [survivor.projectPath])
        XCTAssertEqual(store.navigation, .scope(.all))
        XCTAssertEqual(store.selectedSessionID, survivor.id)
        XCTAssertTrue(store.transcript.messages.isEmpty)
        XCTAssertFalse(store.canLoadEarlierMessages)
        XCTAssertNotNil(store.lastRefreshed)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.toast, "会话已永久删除")
        let saved = try PreferencesFile(url: fixture.preferencesURL).load()
        XCTAssertEqual(saved.favoriteSessions, [survivor.id, "unseen-favorite"])
        XCTAssertTrue(saved.knownProjects.contains(root.projectPath))
        XCTAssertEqual(saved.selectedSessionID, survivor.id)
        XCTAssertNil(saved.selectedProject)

        await store.loadTranscript()

        XCTAssertEqual(store.transcript.messages.map(\.id), ["survivor-after-delete"])
        let calls = await client.calls()
        XCTAssertEqual(
            calls.map(\.method),
            [
                "thread/items/list", "thread/items/list", "thread/delete", "thread/list", "thread/list",
                "thread/items/list",
            ])
        XCTAssertEqual(calls[3].params["archived"], .bool(false))
        XCTAssertEqual(calls[4].params["archived"], .bool(true))
    }

    @MainActor
    func testSuccessfulDeleteWithFailedRefreshRemovesTargetAndReportsPartialOutcome() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let root = session("root")
        let child = session("possible-descendant", subagent: true)
        let client = DeletionClient([
            .success("thread/delete", .object([:])),
            .failure("thread/list", AppServerFailure(message: "List unavailable")),
        ])
        let store = fixture.store(client)
        store.preferences.showSubagents = true
        store.sessions = [root, child]
        store.selectedSessionID = root.id
        store.transcript = Transcript(messages: [message("root-visible")])
        store.preferences.favoriteSessions = [root.id, child.id]
        store.requestSessionDeletion(root)

        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

        XCTAssertEqual(store.sessions.map(\.id), [child.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [child.id])
        XCTAssertEqual(store.selectedSessionID, child.id)
        XCTAssertTrue(store.transcript.messages.isEmpty)
        XCTAssertTrue(store.errorMessage?.contains("会话已删除，但列表刷新失败") == true)
        XCTAssertTrue(store.warnings.first?.contains("派生子会话") == true)
        XCTAssertNil(store.toast)
        XCTAssertFalse(store.isDeletingSession)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/list"])
    }

    @MainActor
    func testRepeatedConfirmationWhileRequestPendingSendsOnlyOneDelete() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let started = expectation(description: "Delete request has reached the fake server")
        let client = DeletionClient(
            [
                .success("thread/delete", .object([:])),
                .success("thread/list", threads([])),
                .success("thread/list", threads([])),
            ], delayedCall: 1, didSuspend: { started.fulfill() })
        let store = fixture.store(client)
        let target = session("target")
        store.sessions = [target]
        store.selectedSessionID = target.id
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let first = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 3)

        XCTAssertTrue(store.isDeletingSession)
        XCTAssertFalse(store.canDeleteSession)
        await store.confirmSessionDeletion(confirmation)
        await store.refresh()
        let pendingCalls = await client.calls()
        XCTAssertEqual(pendingCalls.map(\.method), ["thread/delete"])
        await client.release()
        await first.value

        let calls = await client.calls()
        XCTAssertEqual(calls.filter { $0.method == "thread/delete" }.count, 1)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.selectedSessionID)
        XCTAssertFalse(store.isDeletingSession)
    }

    @MainActor
    func testSelectionChangeDuringDeletionNeverDisplaysPreviousSessionHistory() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let started = expectation(description: "Delete request is suspended before changing selection")
        let target = session("target")
        let other = session("other")
        let client = DeletionClient(
            [
                .success("thread/items/list", history(["target-history"], cursor: "target-older")),
                .failure("thread/delete", AppServerFailure(code: -32600, message: "Thread is busy")),
                .success("thread/items/list", history(["other-history"])),
            ], delayedCall: 2, didSuspend: { started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [target, other]
        store.selectedSessionID = target.id
        await store.loadTranscript()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["target-history"])
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let deletion = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 3)

        store.selectedSessionID = other.id
        XCTAssertTrue(store.transcript.messages.isEmpty)
        XCTAssertFalse(store.canLoadEarlierMessages)
        await store.loadTranscript()
        XCTAssertTrue(store.transcript.messages.isEmpty)
        XCTAssertTrue(store.isLoadingTranscript)

        await client.release()
        await deletion.value
        await store.loadTranscript()

        XCTAssertEqual(store.selectedSessionID, other.id)
        XCTAssertEqual(store.transcript.messages.map(\.id), ["other-history"])
        XCTAssertEqual(store.sessions.map(\.id), [target.id, other.id])
        XCTAssertFalse(store.isLoadingTranscript)
        XCTAssertFalse(store.isDeletingSession)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/items/list", "thread/delete", "thread/items/list"])
        XCTAssertEqual(calls.last?.params["threadId"], .string(other.id))
    }

    @MainActor
    func testShutdownDiscardsInFlightDeletionResultWithoutUpdatingReplacementState() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let started = expectation(description: "Delete request is suspended")
        let client = DeletionClient(
            [.success("thread/delete", .object([:]))], delayedCall: 1,
            didSuspend: { started.fulfill() })
        let store = fixture.store(client)
        let target = session("same-id", project: "old-connection")
        store.sessions = [target]
        store.selectedSessionID = target.id
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let operation = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 3)
        await store.shutdown()
        let replacement = session("same-id", project: "new-connection")
        store.sessions = [replacement]
        store.selectedSessionID = replacement.id
        store.preferences.favoriteSessions = [replacement.id]
        store.transcript = Transcript(messages: [message("replacement-history")])
        store.warnings = ["replacement-warning"]
        let revision = store.refreshRevision

        await client.release()
        await operation.value

        XCTAssertEqual(store.sessions, [replacement])
        XCTAssertEqual(store.selectedSessionID, replacement.id)
        XCTAssertEqual(store.preferences.favoriteSessions, [replacement.id])
        XCTAssertEqual(store.transcript.messages.map(\.id), ["replacement-history"])
        XCTAssertEqual(store.warnings, ["replacement-warning"])
        XCTAssertEqual(store.refreshRevision, revision)
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.toast)
        XCTAssertFalse(store.isDeletingSession)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
    }

    @MainActor
    func testConfirmationFromPreviousConnectionDoesNotSendDelete() async throws {
        let fixture = try DeletionFixture()
        defer { fixture.remove() }
        let client = DeletionClient([])
        let store = fixture.store(client)
        let target = session("target")
        store.sessions = [target]
        store.selectedSessionID = target.id
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        await store.shutdown()

        await store.confirmSessionDeletion(confirmation)

        XCTAssertEqual(store.sessions, [target])
        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertFalse(store.isDeletingSession)
        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
    }

    private func session(_ identifier: String, project: String = "project", subagent: Bool = false) -> SessionRecord {
        SessionRecord(
            id: identifier, projectPath: "/tmp/codex-deletion-tests/" + project,
            title: identifier, createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2), historyMode: "paginated", isSubagent: subagent)
    }

    private func message(_ identifier: String) -> SessionMessage {
        SessionMessage(id: identifier, role: .assistant, text: identifier)
    }

    private func threads(_ records: [SessionRecord]) -> JSONValue {
        .object([
            "data": .array(
                records.map { record in
                    .object([
                        "id": .string(record.id), "cwd": .string(record.projectPath), "name": .string(record.title),
                        "createdAt": .number(record.createdAt.timeIntervalSince1970),
                        "updatedAt": .number(record.updatedAt.timeIntervalSince1970),
                        "historyMode": .string(record.historyMode), "source": .string("cli"),
                    ])
                }), "nextCursor": .null,
        ])
    }

    private func history(_ identifiers: [String], cursor: String? = nil) -> JSONValue {
        .object([
            "data": .array(
                identifiers.map { identifier in
                    .object([
                        "item": .object([
                            "id": .string(identifier), "type": .string("agentMessage"), "text": .string(identifier),
                        ])
                    ])
                }), "nextCursor": cursor.map(JSONValue.string) ?? .null,
        ])
    }
}

private struct DeletionFixture {
    let directory: URL
    let preferencesURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessionDeletionTest-" + UUID().uuidString)
        preferencesURL = directory.appendingPathComponent("preferences.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    @MainActor
    func store(_ client: DeletionClient) -> AppStore {
        AppStore(repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private actor DeletionClient: AppServerRequesting {
    struct Call: Sendable {
        let method: String
        let params: JSONValue
    }

    enum Step: Sendable {
        case success(String, JSONValue)
        case failure(String, AppServerFailure)

        var method: String {
            switch self {
            case .success(let method, _), .failure(let method, _): return method
            }
        }
    }

    private var steps: [Step]
    private var recorded: [Call] = []
    private let delayedCall: Int?
    private let didSuspend: (@Sendable () -> Void)?
    private var suspended: CheckedContinuation<Void, Never>?

    init(_ steps: [Step], delayedCall: Int? = nil, didSuspend: (@Sendable () -> Void)? = nil) {
        self.steps = steps
        self.delayedCall = delayedCall
        self.didSuspend = didSuspend
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        recorded.append(Call(method: method, params: params))
        guard !steps.isEmpty else { throw AppServerFailure(message: "Unexpected deletion test request: " + method) }
        let step = steps.removeFirst()
        guard step.method == method else {
            throw AppServerFailure(message: "Unexpected deletion test method: " + method)
        }
        if recorded.count == delayedCall {
            await withCheckedContinuation { continuation in
                suspended = continuation
                didSuspend?()
            }
        }
        switch step {
        case .success(_, let response): return response
        case .failure(_, let failure): throw failure
        }
    }

    func calls() -> [Call] { recorded }

    func release() {
        suspended?.resume()
        suspended = nil
    }
}
