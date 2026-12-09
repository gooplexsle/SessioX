import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class SessionMutationRaceTests: XCTestCase {
    @MainActor
    func testDeletedNotificationsFilterSuspendedSnapshotAndLateStartedNotifications() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let known = mutationSession("known")
        let unknown = mutationSession("previously-unseen")
        let survivor = mutationSession("survivor")
        let started = expectation(description: "The old session list is suspended")
        let client = MutationClient(
            [
                .success("thread/list", mutationThreads([known, unknown, survivor])),
                .success("thread/list", mutationThreads([])),
            ], suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [known, survivor]
        store.preferences.favoriteSessions = [known.id, unknown.id, survivor.id, "unrelated-unseen"]
        let refresh = Task { await store.refresh() }
        await fulfillment(of: [started], timeout: 2)

        for record in [known, unknown] {
            store.receive(mutationNotification("thread/deleted", record.id))
            store.receive(
                AppServerNotification(method: "thread/started", params: .object(["thread": mutationThread(record)])))
        }
        XCTAssertEqual(store.sessions.map(\.id), [survivor.id])
        await client.release(1)
        await refresh.value

        XCTAssertEqual(store.sessions.map(\.id), [survivor.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [survivor.id, "unrelated-unseen"])
        XCTAssertFalse(store.isLoading)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/list", "thread/list"])
    }

    @MainActor
    func testArchiveNotificationsOverrideSnapshotAlreadyInFlight() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let archivedDuringRefresh = mutationSession("archive-now")
        let restoredDuringRefresh = mutationSession("restore-now", archived: true)
        let survivor = mutationSession("unchanged")
        let started = expectation(description: "The old archive flags are awaiting a list response")
        let client = MutationClient(
            [
                .success("thread/list", mutationThreads([archivedDuringRefresh, survivor])),
                .success("thread/list", mutationThreads([restoredDuringRefresh])),
            ], suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [archivedDuringRefresh, restoredDuringRefresh, survivor]
        let refresh = Task { await store.refresh() }
        await fulfillment(of: [started], timeout: 2)

        store.receive(mutationNotification("thread/archived", archivedDuringRefresh.id))
        store.receive(mutationNotification("thread/unarchived", restoredDuringRefresh.id))
        await client.release(1)
        await refresh.value

        XCTAssertEqual(store.sessions.first { $0.id == archivedDuringRefresh.id }?.isArchived, true)
        XCTAssertEqual(store.sessions.first { $0.id == restoredDuringRefresh.id }?.isArchived, false)
        XCTAssertEqual(store.sessions.first { $0.id == survivor.id }?.isArchived, false)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/list", "thread/list"])
    }

    @MainActor
    func testShutdownDiscardsSuspendedSessionListFromPreviousConnection() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let old = mutationSession("same-id", project: "old")
        let replacement = mutationSession("same-id", project: "replacement")
        let started = expectation(description: "Previous connection list is suspended")
        let client = MutationClient(
            [
                .success("thread/list", mutationThreads([old])),
                .success("thread/list", mutationThreads([])),
            ], suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [old]
        let refresh = Task { await store.refresh() }
        await fulfillment(of: [started], timeout: 2)
        await store.shutdown()
        store.sessions = [replacement]
        store.selectedSessionID = replacement.id
        store.warnings = ["replacement-warning"]
        let revision = store.refreshRevision

        await client.release(1)
        await refresh.value

        XCTAssertEqual(store.sessions, [replacement])
        XCTAssertEqual(store.warnings, ["replacement-warning"])
        XCTAssertEqual(store.refreshRevision, revision)
        XCTAssertNil(store.lastRefreshed)
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isLoading)
    }

    @MainActor
    func testSuccessfulDeletionRecoverySurvivesDismissAndCleansKnownDescendants() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("root", project: "deleted")
        let child = mutationSession("child", project: "deleted", subagent: true)
        let survivor = mutationSession("survivor", project: "remaining")
        let started = expectation(description: "Recovery waits for a fresh complete session list")
        let client = MutationClient(
            [
                .success("thread/delete", .object([:])),
                .failure("thread/list", AppServerFailure(message: "List unavailable")),
                .success("thread/list", mutationThreads([survivor])),
                .success("thread/list", mutationThreads([])),
            ], suspendedCalls: [3], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.preferences.showSubagents = true
        store.sessions = [target, child, survivor]
        store.navigation = .project(target.projectPath)
        store.selectedSessionID = target.id
        store.preferences.favoriteSessions = [target.id, child.id, survivor.id, "unseen-favorite"]
        store.preferences.favoriteProjects = [target.projectPath, survivor.projectPath, "/tmp/unseen-project"]
        store.requestSessionDeletion(target)
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

        XCTAssertEqual(store.sessionDeletionRecovery, .deletedNeedsRefresh)
        store.dismissAlert()
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.sessionDeletionRecovery, .deletedNeedsRefresh)
        let recovery = Task { await store.refreshAfterSessionDeletion() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(store.isRefreshingAfterDeletion)
        XCTAssertFalse(store.canDeleteSession)
        XCTAssertFalse(store.canArchiveSession)
        await store.refreshAfterSessionDeletion()
        await client.release(3)
        await recovery.value

        XCTAssertEqual(store.sessions.map(\.id), [survivor.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [survivor.id, "unseen-favorite"])
        XCTAssertEqual(store.preferences.favoriteProjects, [survivor.projectPath, "/tmp/unseen-project"])
        XCTAssertEqual(store.navigation, .scope(.all))
        XCTAssertNil(store.sessionDeletionRecovery)
        XCTAssertFalse(store.isRefreshingAfterDeletion)
        XCTAssertNil(store.errorMessage)
        let saved = try PreferencesFile(url: fixture.preferencesURL).load()
        XCTAssertEqual(saved.favoriteSessions, store.preferences.favoriteSessions)
        XCTAssertEqual(saved.favoriteProjects, store.preferences.favoriteProjects)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/list", "thread/list", "thread/list"])
        XCTAssertEqual(calls[2].params["archived"], .bool(false))
        XCTAssertEqual(calls[3].params["archived"], .bool(true))
        XCTAssertTrue(calls[2].params["sourceKinds"].array.contains(.string("subAgent")))
        XCTAssertTrue(calls[3].params["sourceKinds"].array.contains(.string("subAgent")))
    }

    @MainActor
    func testUncertainDeletionRecoveryResolvesPresentAndAbsentTargetsWithoutRetry() async throws {
        for targetStillExists in [true, false] {
            let fixture = try MutationFixture()
            defer { fixture.remove() }
            let target = mutationSession("uncertain", project: "target-project")
            let survivor = mutationSession("survivor", project: "other-project")
            let remaining = targetStillExists ? [target, survivor] : [survivor]
            let client = MutationClient([
                .failure("thread/delete", AppServerFailure(message: "Connection closed before reply")),
                .success("thread/list", mutationThreads(remaining)),
                .success("thread/list", mutationThreads([])),
            ])
            let store = fixture.store(client)
            store.sessions = [target, survivor]
            store.preferences.favoriteSessions = [target.id, survivor.id, "unseen"]
            store.preferences.favoriteProjects = [target.projectPath, survivor.projectPath]
            store.requestSessionDeletion(target)
            await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
            XCTAssertEqual(store.sessionDeletionRecovery, .outcomeUnknown)
            XCTAssertEqual(store.sessions, [target, survivor])
            let beforeRecovery = await client.calls()
            XCTAssertEqual(beforeRecovery.map(\.method), ["thread/delete"])
            store.dismissAlert()

            await store.refreshAfterSessionDeletion()

            XCTAssertEqual(Set(store.sessions.map(\.id)), Set(remaining.map(\.id)))
            XCTAssertEqual(store.preferences.favoriteSessions.contains(target.id), targetStillExists)
            XCTAssertEqual(store.preferences.favoriteProjects.contains(target.projectPath), targetStillExists)
            XCTAssertTrue(store.preferences.favoriteSessions.contains("unseen"))
            XCTAssertNil(store.sessionDeletionRecovery)
            XCTAssertNil(store.errorMessage)
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/list", "thread/list"])
        }
    }

    @MainActor
    func testRecoveryKeepsHiddenSubagentFavoritesFromActiveAndArchivedSources() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("deleted", project: "deleted-project")
        let activeChild = mutationSession("hidden-active", project: "active-project", subagent: true)
        let archivedChild = mutationSession(
            "hidden-archived", project: "archived-project", archived: true, subagent: true)
        let client = MutationClient([
            .success("thread/delete", .object([:])),
            .failure("thread/list", AppServerFailure(message: "Temporary list failure")),
            .success("thread/list", mutationThreads([activeChild])),
            .success("thread/list", mutationThreads([archivedChild])),
        ])
        let store = fixture.store(client)
        store.preferences.showSubagents = false
        store.sessions = [target, activeChild, archivedChild]
        store.preferences.favoriteSessions = [target.id, activeChild.id, archivedChild.id, "never-loaded"]
        store.preferences.favoriteProjects = [target.projectPath, activeChild.projectPath, archivedChild.projectPath]
        store.requestSessionDeletion(target)
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
        store.dismissAlert()

        await store.refreshAfterSessionDeletion()

        XCTAssertEqual(store.preferences.favoriteSessions, [activeChild.id, archivedChild.id, "never-loaded"])
        XCTAssertEqual(store.preferences.favoriteProjects, [activeChild.projectPath, archivedChild.projectPath])
        XCTAssertTrue(store.visibleSessions.isEmpty)
        XCTAssertNil(store.sessionDeletionRecovery)
        let calls = await client.calls()
        XCTAssertEqual(calls.filter { $0.method == "thread/delete" }.count, 1)
        for call in calls.filter({ $0.method == "thread/list" }) {
            XCTAssertTrue(call.params["sourceKinds"].array.contains(.string("subAgent")))
        }
    }

    @MainActor
    func testFailedRecoveryRetainsBaselineUntilLaterSuccessfulRefresh() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("root")
        let child = mutationSession("child", subagent: true)
        let client = MutationClient([
            .success("thread/delete", .object([:])),
            .failure("thread/list", AppServerFailure(message: "First list failure")),
            .failure("thread/list", AppServerFailure(message: "Recovery still unavailable")),
            .success("thread/list", mutationThreads([])),
            .success("thread/list", mutationThreads([])),
        ])
        let store = fixture.store(client)
        store.sessions = [target, child]
        store.preferences.favoriteSessions = [target.id, child.id, "unseen"]
        store.preferences.favoriteProjects = [target.projectPath]
        store.requestSessionDeletion(target)
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
        store.dismissAlert()

        await store.refreshAfterSessionDeletion()

        XCTAssertEqual(store.sessionDeletionRecovery, .deletedNeedsRefresh)
        XCTAssertEqual(store.sessions.map(\.id), [child.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [child.id, "unseen"])
        XCTAssertFalse(store.isRefreshingAfterDeletion)
        XCTAssertNotNil(store.errorMessage)
        store.dismissAlert()
        await store.refreshAfterSessionDeletion()

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertEqual(store.preferences.favoriteSessions, ["unseen"])
        XCTAssertTrue(store.preferences.favoriteProjects.isEmpty)
        XCTAssertNil(store.sessionDeletionRecovery)
        let calls = await client.calls()
        XCTAssertEqual(
            calls.map(\.method), ["thread/delete", "thread/list", "thread/list", "thread/list", "thread/list"])
    }

    @MainActor
    func testEarlierDeletionBaselineSurvivesLaterExplicitRejection() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("deleted-root", project: "deleted-project")
        let child = mutationSession("deleted-child", project: "deleted-project", subagent: true)
        let survivor = mutationSession("survivor", project: "remaining-project")
        let client = MutationClient([
            .success("thread/delete", .object([:])),
            .failure("thread/list", AppServerFailure(message: "List unavailable")),
            .failure("thread/delete", AppServerFailure(code: -32600, message: "Survivor is busy")),
            .success("thread/list", mutationThreads([survivor])),
            .success("thread/list", mutationThreads([])),
        ])
        let store = fixture.store(client)
        store.sessions = [target, child, survivor]
        store.preferences.favoriteSessions = [target.id, child.id, survivor.id, "unseen"]
        store.preferences.favoriteProjects = [target.projectPath, survivor.projectPath]
        store.requestSessionDeletion(target)
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
        store.dismissAlert()
        store.requestSessionDeletion(survivor)
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
        XCTAssertTrue(store.errorMessage?.contains("Survivor is busy") == true)
        XCTAssertEqual(store.preferences.favoriteSessions, [child.id, survivor.id, "unseen"])
        store.dismissAlert()

        await store.refreshAfterSessionDeletion()

        XCTAssertEqual(store.sessions.map(\.id), [survivor.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [survivor.id, "unseen"])
        XCTAssertEqual(store.preferences.favoriteProjects, [survivor.projectPath])
        XCTAssertNil(store.sessionDeletionRecovery)
        XCTAssertNil(store.errorMessage)
        let calls = await client.calls()
        XCTAssertEqual(
            calls.map(\.method), ["thread/delete", "thread/list", "thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(
            calls.filter { $0.method == "thread/delete" }.map { $0.params["threadId"] },
            [.string(target.id), .string(survivor.id)])
    }

    @MainActor
    func testConnectionClosedInvalidatesPendingDeleteWithoutAcceptingDelayedSuccess() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("pending")
        let started = expectation(description: "The connection closes before delete replies")
        let client = MutationClient(
            [.success("thread/delete", .object([:]))],
            suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [target]
        store.preferences.favoriteSessions = [target.id]
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let deletion = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 2)

        store.receive(
            AppServerNotification(
                method: "connection/closed", params: .object(["message": .string("Synthetic disconnect")])))

        XCTAssertFalse(store.isDeletingSession)
        XCTAssertEqual(store.sessionDeletionRecovery, .outcomeUnknown)
        XCTAssertTrue(store.errorMessage?.contains("无法确认") == true)
        let revision = store.refreshRevision
        await client.release(1)
        await deletion.value
        XCTAssertEqual(store.sessions.map(\.id), [target.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [target.id])
        XCTAssertEqual(store.refreshRevision, revision)
        XCTAssertEqual(store.sessionDeletionRecovery, .outcomeUnknown)
        XCTAssertNil(store.toast)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
    }

    @MainActor
    func testAuthoritativeSnapshotExpiresEarlierArchiveEventsBeforeLaterStatusUpdates() async throws {
        for archived in [true, false] {
            let fixture = try MutationFixture()
            defer { fixture.remove() }
            let target = mutationSession("target", archived: archived)
            let client = MutationClient([
                .success("thread/list", mutationThreads(archived ? [] : [target])),
                .success("thread/list", mutationThreads(archived ? [target] : [])),
            ])
            let store = fixture.store(client)
            store.sessions = [target]
            store.receive(mutationNotification(archived ? "thread/unarchived" : "thread/archived", target.id))
            XCTAssertEqual(store.sessions.first?.isArchived, !archived)

            await store.refresh()

            XCTAssertEqual(store.sessions.first?.isArchived, archived)
            store.receive(
                AppServerNotification(
                    method: "thread/status/changed",
                    params: .object([
                        "threadId": .string(target.id), "status": .object(["type": .string("idle")]),
                    ])))
            XCTAssertEqual(store.sessions.first?.isArchived, archived)
            store.receive(
                AppServerNotification(
                    method: "thread/name/updated",
                    params: .object([
                        "threadId": .string(target.id), "threadName": .string("Renamed after refresh"),
                    ])))
            XCTAssertEqual(store.sessions.first?.title, "Renamed after refresh")
            XCTAssertEqual(store.sessions.first?.isArchived, archived)
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), ["thread/list", "thread/list"])
        }
    }

    @MainActor
    func testEarlierArchiveEventCannotConfirmNewOperationAfterConnectionCloses() async throws {
        for archived in [true, false] {
            let fixture = try MutationFixture()
            defer { fixture.remove() }
            let target = mutationSession("target", archived: !archived)
            let method = archived ? "thread/archive" : "thread/unarchive"
            let result: JSONValue = archived ? .object([:]) : .object(["thread": mutationThread(target)])
            let started = expectation(description: "A new archive mutation waits after an older event was superseded")
            let client = MutationClient(
                [
                    .success("thread/list", mutationThreads(archived ? [target] : [])),
                    .success("thread/list", mutationThreads(archived ? [] : [target])),
                    .success(method, result),
                ], suspendedCalls: [3], didSuspend: { _ in started.fulfill() })
            let store = fixture.store(client)
            store.sessions = [target]
            store.receive(mutationNotification(archived ? "thread/archived" : "thread/unarchived", target.id))
            await store.refresh()
            XCTAssertEqual(store.sessions.first?.isArchived, !archived)
            let operation = Task { await store.setSessionArchived(target, archived: archived) }
            await fulfillment(of: [started], timeout: 2)

            store.receive(
                AppServerNotification(
                    method: "connection/closed", params: .object(["message": .string("Synthetic disconnect")])))

            XCTAssertFalse(store.isMutatingSession)
            XCTAssertTrue(store.errorMessage?.contains("无法确认") == true)
            XCTAssertEqual(store.sessions.first?.isArchived, !archived)
            XCTAssertNil(store.toast)
            await client.release(3)
            await operation.value
            XCTAssertTrue(store.errorMessage?.contains("无法确认") == true)
            XCTAssertEqual(store.sessions.first?.isArchived, !archived)
            XCTAssertNil(store.toast)
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), ["thread/list", "thread/list", method])
        }
    }
}

struct MutationFixture {
    let directory: URL
    let preferencesURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessionMutationTest-" + UUID().uuidString)
        preferencesURL = directory.appendingPathComponent("preferences.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    @MainActor
    func store(_ client: MutationClient) -> AppStore {
        AppStore(repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

actor MutationClient: AppServerRequesting {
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
    private let suspendedCalls: Set<Int>
    private let didSuspend: (@Sendable (Int) -> Void)?
    private var suspended: [Int: CheckedContinuation<Void, Error>] = [:]

    init(_ steps: [Step], suspendedCalls: Set<Int> = [], didSuspend: (@Sendable (Int) -> Void)? = nil) {
        self.steps = steps
        self.suspendedCalls = suspendedCalls
        self.didSuspend = didSuspend
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        recorded.append(Call(method: method, params: params))
        let callNumber = recorded.count
        guard !steps.isEmpty else { throw AppServerFailure(message: "Unexpected mutation test request: " + method) }
        let step = steps.removeFirst()
        guard step.method == method else {
            throw AppServerFailure(message: "Unexpected mutation test method: " + method)
        }
        if suspendedCalls.contains(callNumber) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                suspended[callNumber] = continuation
                didSuspend?(callNumber)
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    await self?.expire(callNumber)
                }
            }
        }
        switch step {
        case .success(_, let result): return result
        case .failure(_, let failure): throw failure
        }
    }

    func calls() -> [Call] { recorded }

    func release(_ callNumber: Int) {
        suspended.removeValue(forKey: callNumber)?.resume()
    }

    private func expire(_ callNumber: Int) {
        suspended.removeValue(forKey: callNumber)?.resume(
            throwing: AppServerFailure(message: "Mutation test gate timed out"))
    }
}

func mutationSession(_ identifier: String, project: String = "project", archived: Bool = false, subagent: Bool = false)
    -> SessionRecord
{
    SessionRecord(
        id: identifier, projectPath: "/tmp/codex-mutation-tests/" + project, title: identifier,
        createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
        source: subagent ? "subAgent" : "cli", historyMode: "paginated", isArchived: archived, isSubagent: subagent)
}

func mutationThread(_ record: SessionRecord) -> JSONValue {
    .object([
        "id": .string(record.id), "cwd": .string(record.projectPath), "name": .string(record.title),
        "createdAt": .number(record.createdAt.timeIntervalSince1970),
        "updatedAt": .number(record.updatedAt.timeIntervalSince1970),
        "historyMode": .string(record.historyMode), "source": .string(record.isSubagent ? "subAgent" : "cli"),
    ])
}

func mutationThreads(_ records: [SessionRecord]) -> JSONValue {
    .object(["data": .array(records.map(mutationThread)), "nextCursor": .null])
}

func mutationNotification(_ method: String, _ identifier: String) -> AppServerNotification {
    AppServerNotification(method: method, params: .object(["threadId": .string(identifier)]))
}
