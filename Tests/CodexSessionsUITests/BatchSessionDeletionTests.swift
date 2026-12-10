import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class BatchSessionDeletionTests: XCTestCase {
    @MainActor
    func testGlobalArchivedBatchSelectionTracksOnlyVisibleArchivedSessions() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("needle-one", project: "first-project", archived: true)
        let second = mutationSession("needle-two", project: "second-project", archived: true)
        let outsideSearch = mutationSession("outside-search", project: "third-project", archived: true)
        let hiddenSubagent = mutationSession(
            "needle-subagent", project: "first-project", archived: true, subagent: true)
        let active = mutationSession("needle-active", project: "first-project")
        let client = MutationClient([])
        let store = fixture.store(client)
        store.sessions = [first, second, outsideSearch, hiddenSubagent, active]
        store.navigation = .scope(.archived)
        store.search = "needle"

        XCTAssertTrue(store.supportsBatchSelection)
        XCTAssertTrue(store.canBatchSelect)
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()

        XCTAssertEqual(store.batchSelectedSessionIDs, [first.id, second.id])
        store.toggleBatchSelection(outsideSearch)
        store.toggleBatchSelection(active)
        store.toggleBatchSelection(hiddenSubagent)
        XCTAssertEqual(store.batchSelectedSessionIDs, [first.id, second.id])

        store.requestBatchSessionDeletion()

        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertTrue(confirmation.isBatch)
        XCTAssertTrue(confirmation.isArchivedBatch)
        XCTAssertEqual(confirmation.sessions.map(\.id), [first.id, second.id])
        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
    }

    @MainActor
    func testGlobalArchivedBatchConfirmationRejectsTargetThatBecameActive() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let selected = mutationSession("selected", project: "first-project", archived: true)
        let survivor = mutationSession("survivor", project: "second-project", archived: true)
        let client = MutationClient([])
        let store = fixture.store(client)
        store.sessions = [selected, survivor]
        store.navigation = .scope(.archived)
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()

        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertEqual(confirmation.sessions.map(\.id), [selected.id, survivor.id])

        let activeSelection = mutationSession("selected", project: "first-project")
        store.sessions = [activeSelection, survivor]

        await store.confirmSessionDeletion(confirmation)

        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(store.sessions, [activeSelection, survivor])
        XCTAssertEqual(store.sessions.map(\.isArchived), [false, true])
    }

    @MainActor
    func testGlobalArchivedBatchDeletionIsSerialLockedAndRefreshes() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("needle-one", project: "first-project", archived: true)
        let second = mutationSession("needle-two", project: "second-project", archived: true)
        let outsideSearch = mutationSession("outside-search", project: "third-project", archived: true)
        let hiddenSubagent = mutationSession(
            "needle-subagent", project: "first-project", archived: true, subagent: true)
        let active = mutationSession("needle-active", project: "first-project")
        let firstDeleteStarted = expectation(description: "The first archived deletion is in progress")
        let refreshStarted = expectation(description: "The list refresh remains inside the deletion lock")
        let client = MutationClient(
            [
                .success("thread/delete", .object([:])),
                .success("thread/delete", .object([:])),
                .success("thread/list", mutationThreads([active])),
                .success("thread/list", mutationThreads([outsideSearch, hiddenSubagent])),
            ], suspendedCalls: [1, 3],
            didSuspend: { call in
                if call == 1 { firstDeleteStarted.fulfill() }
                if call == 3 { refreshStarted.fulfill() }
            })
        let store = fixture.store(client)
        store.sessions = [first, second, outsideSearch, hiddenSubagent, active]
        store.navigation = .scope(.archived)
        store.search = "needle"
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let batch = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [firstDeleteStarted], timeout: 2)

        XCTAssertTrue(store.isDeletionInteractionLocked)
        XCTAssertFalse(store.canBatchSelect)
        XCTAssertEqual(store.deletionProgressText, "正在删除 1/2")
        store.selectAllVisibleSessions()
        await store.confirmSessionDeletion(confirmation)
        let pendingCalls = await client.calls()
        XCTAssertEqual(pendingCalls.map(\.method), ["thread/delete"])

        await client.release(1)
        await fulfillment(of: [refreshStarted], timeout: 2)

        XCTAssertTrue(store.isDeletionInteractionLocked)
        XCTAssertFalse(store.canBatchSelect)
        XCTAssertEqual(store.deletionProgressText, "正在更新会话列表")
        await client.release(3)
        await batch.value

        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(calls.prefix(2).map { $0.params["threadId"] }, [.string(first.id), .string(second.id)])
        XCTAssertEqual(Set(store.sessions.map(\.id)), [active.id, outsideSearch.id, hiddenSubagent.id])
        XCTAssertEqual(store.projects.first { $0.path == second.projectPath }?.sessionCount, 0)
        XCTAssertTrue(store.preferences.knownProjects.contains(second.projectPath))
        XCTAssertTrue(store.toast?.contains("2") == true)
        XCTAssertFalse(store.isDeletionInteractionLocked)
        XCTAssertTrue(store.canBatchSelect)
        XCTAssertNil(store.pendingSessionDeletion)
    }

    @MainActor
    func testGlobalArchivedBatchStopsAfterExplicitFailureAndRefreshesConfirmedDeletion() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("alpha-archived", project: "first-project", archived: true)
        let rejected = mutationSession("bravo-archived", project: "second-project", archived: true)
        let unattempted = mutationSession("charlie-archived", project: "third-project", archived: true)
        let active = mutationSession("active")
        let client = MutationClient([
            .success("thread/delete", .object([:])),
            .failure("thread/delete", AppServerFailure(code: -32600, message: "Thread is busy")),
            .success("thread/list", mutationThreads([active])),
            .success("thread/list", mutationThreads([rejected, unattempted])),
        ])
        let store = fixture.store(client)
        store.sessions = [first, rejected, unattempted, active]
        store.navigation = .scope(.archived)
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()

        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(calls.prefix(2).map { $0.params["threadId"] }, [.string(first.id), .string(rejected.id)])
        XCTAssertEqual(Set(store.sessions.map(\.id)), [rejected.id, unattempted.id, active.id])
        XCTAssertTrue(store.errorMessage?.contains("已删除 1 个") == true)
        XCTAssertTrue(store.errorMessage?.contains("1 项删除失败") == true)
        XCTAssertTrue(store.errorMessage?.contains("Thread is busy") == true)
        XCTAssertNil(store.toast)
        XCTAssertFalse(store.isDeletionInteractionLocked)
    }

    @MainActor
    func testBatchSelectionIsLimitedToVisibleSessionsInCurrentProject() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("alpha")
        let second = mutationSession("bravo")
        let archived = mutationSession("charlie", archived: true)
        let hidden = mutationSession("hidden", subagent: true)
        let foreign = mutationSession("foreign", project: "other")
        let client = MutationClient([])
        let store = fixture.store(client)
        store.sessions = [first, second, archived, hidden, foreign]
        XCTAssertFalse(store.canBatchSelect)
        store.toggleBatchSelectionMode()
        XCTAssertFalse(store.isBatchSelecting)
        store.navigation = .project(first.projectPath)
        XCTAssertTrue(store.canBatchSelect)
        store.toggleBatchSelectionMode()
        XCTAssertTrue(store.isBatchSelecting)

        store.selectAllVisibleSessions()

        XCTAssertEqual(store.batchSelectedSessionIDs, [first.id, second.id])
        store.toggleBatchSelection(archived)
        store.toggleBatchSelection(hidden)
        store.toggleBatchSelection(foreign)
        XCTAssertEqual(store.batchSelectedSessionIDs, [first.id, second.id])
        store.showArchivedInProject = true
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        store.selectAllVisibleSessions()
        XCTAssertEqual(store.batchSelectedSessionIDs, [archived.id])
        store.invertBatchSelection()
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        store.invertBatchSelection()
        XCTAssertEqual(store.batchSelectedSessionIDs, [archived.id])
        store.showArchivedInProject = false
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        store.selectAllVisibleSessions()
        store.toggleBatchSelection(second)
        store.invertBatchSelection()
        XCTAssertEqual(store.batchSelectedSessionIDs, [second.id])
        store.selectAllVisibleSessions()
        store.search = "alpha"
        XCTAssertEqual(store.batchSelectedSessionIDs, [first.id])
        store.invertBatchSelection()
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        store.invertBatchSelection()
        XCTAssertEqual(store.batchSelectedSessionIDs, [first.id])
        store.search = ""
        store.selectAllVisibleSessions()
        store.showArchivedInProject = true
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        store.selectAllVisibleSessions()
        store.showArchivedInProject = false
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        store.selectAllVisibleSessions()
        store.navigation = .project(foreign.projectPath)
        XCTAssertTrue(store.batchSelectedSessionIDs.isEmpty)
        XCTAssertFalse(store.isBatchSelecting)
        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
    }

    @MainActor
    func testBatchConfirmationCapturesTargetsDespiteLaterSelectionChanges() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("alpha", archived: true)
        let second = mutationSession("bravo", archived: true)
        let unselected = mutationSession("charlie", archived: true)
        let client = MutationClient([
            .success("thread/delete", .object([:])),
            .success("thread/delete", .object([:])),
            .success("thread/list", mutationThreads([])),
            .success("thread/list", mutationThreads([unselected])),
        ])
        let store = fixture.store(client)
        store.sessions = [first, second, unselected]
        store.navigation = .project(first.projectPath)
        store.showArchivedInProject = true
        store.toggleBatchSelectionMode()
        store.toggleBatchSelection(first)
        store.toggleBatchSelection(second)
        store.requestBatchSessionDeletion()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertEqual(confirmation.sessions.map(\.id), [first.id, second.id])
        XCTAssertEqual(confirmation.session.id, first.id)
        XCTAssertTrue(confirmation.isArchivedBatch)
        store.toggleBatchSelection(first)
        store.toggleBatchSelection(unselected)
        store.selectedSessionID = unselected.id
        XCTAssertEqual(confirmation.sessions.map(\.id), [first.id, second.id])
        store.dismissAlert()
        XCTAssertNil(store.pendingSessionDeletion)

        await store.confirmSessionDeletion(confirmation)

        XCTAssertEqual(store.sessions.map(\.id), [unselected.id])
        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertFalse(store.isDeletingSession)
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.toast?.contains("2") == true)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(calls.prefix(2).map { $0.params["threadId"] }, [.string(first.id), .string(second.id)])
    }

    @MainActor
    func testBatchRequestsAreSerialAndConfirmedFailuresAllowLaterTargets() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("alpha")
        let rejected = mutationSession("bravo")
        let last = mutationSession("charlie")
        let started = expectation(description: "The first batch deletion is still waiting")
        let client = MutationClient(
            [
                .success("thread/delete", .object([:])),
                .failure("thread/delete", AppServerFailure(code: -32600, message: "Thread is busy")),
                .success("thread/delete", .object([:])),
                .success("thread/list", mutationThreads([rejected])),
                .success("thread/list", mutationThreads([])),
            ], suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [first, rejected, last]
        store.navigation = .project(first.projectPath)
        store.preferences.favoriteSessions = [first.id, rejected.id, last.id]
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let batch = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 2)

        XCTAssertTrue(store.isDeletingSession)
        XCTAssertNotNil(store.deletionProgressText)
        XCTAssertFalse(store.canBatchSelect)
        await store.confirmSessionDeletion(confirmation)
        let pending = await client.calls()
        XCTAssertEqual(pending.map(\.method), ["thread/delete"])
        await client.release(1)
        await batch.value

        XCTAssertEqual(store.sessions.map(\.id), [rejected.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [rejected.id])
        XCTAssertFalse(store.isDeletingSession)
        XCTAssertNil(store.deletionProgressText)
        XCTAssertNil(store.sessionDeletionRecovery)
        XCTAssertTrue(store.errorMessage?.contains("2") == true)
        XCTAssertTrue(store.errorMessage?.contains("1") == true)
        XCTAssertTrue(store.errorMessage?.contains("Thread is busy") == true)
        let calls = await client.calls()
        XCTAssertEqual(
            calls.map(\.method), ["thread/delete", "thread/delete", "thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(
            calls.prefix(3).map { $0.params["threadId"] }, [.string(first.id), .string(rejected.id), .string(last.id)])
    }

    @MainActor
    func testUncertainBatchResultStopsLaterDeletesAndRefreshesOnlyWhenRequested() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("alpha")
        let uncertain = mutationSession("bravo")
        let unattempted = mutationSession("charlie")
        let client = MutationClient([
            .success("thread/delete", .object([:])),
            .failure("thread/delete", AppServerFailure(message: "Connection lost before reply")),
            .success("thread/list", mutationThreads([uncertain, unattempted])),
            .success("thread/list", mutationThreads([])),
        ])
        let store = fixture.store(client)
        store.sessions = [first, uncertain, unattempted]
        store.navigation = .project(first.projectPath)
        store.preferences.favoriteSessions = [first.id, uncertain.id, unattempted.id]
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()

        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

        XCTAssertEqual(store.sessions.map(\.id), [uncertain.id, unattempted.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [uncertain.id, unattempted.id])
        XCTAssertEqual(store.sessionDeletionRecovery, .outcomeUnknown)
        XCTAssertTrue(store.errorMessage?.contains("无法确认") == true)
        XCTAssertTrue(store.errorMessage?.contains("1") == true)
        XCTAssertFalse(store.isDeletingSession)
        XCTAssertNil(store.toast)
        let beforeRecovery = await client.calls()
        XCTAssertEqual(beforeRecovery.map(\.method), ["thread/delete", "thread/delete"])
        XCTAssertEqual(beforeRecovery.map { $0.params["threadId"] }, [.string(first.id), .string(uncertain.id)])
        store.dismissAlert()

        await store.refreshAfterSessionDeletion()

        XCTAssertEqual(Set(store.sessions.map(\.id)), [uncertain.id, unattempted.id])
        XCTAssertNil(store.sessionDeletionRecovery)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/delete", "thread/list", "thread/list"])
    }

    @MainActor
    func testDeletedDescendantNotificationSkipsDuplicateBatchDelete() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let parent = mutationSession("alpha-parent")
        let child = mutationSession("bravo-child", subagent: true)
        let unrelated = mutationSession("charlie-unrelated")
        let started = expectation(description: "Parent deletion awaits its reply")
        let client = MutationClient(
            [
                .success("thread/delete", .object([:])),
                .success("thread/delete", .object([:])),
                .success("thread/list", mutationThreads([])),
                .success("thread/list", mutationThreads([])),
            ], suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.preferences.showSubagents = true
        store.sessions = [parent, child, unrelated]
        store.navigation = .project(parent.projectPath)
        store.preferences.favoriteSessions = [parent.id, child.id, unrelated.id]
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let batch = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 2)

        store.receive(mutationNotification("thread/deleted", child.id))
        await client.release(1)
        await batch.value

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.preferences.favoriteSessions.isEmpty)
        XCTAssertNil(store.errorMessage)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(calls.prefix(2).map { $0.params["threadId"] }, [.string(parent.id), .string(unrelated.id)])
        XCTAssertTrue(store.toast?.contains("3") == true)
    }

    @MainActor
    func testShutdownStopsBatchBeforeNextTargetAndPreservesReplacementState() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("alpha", project: "previous")
        let second = mutationSession("bravo", project: "previous")
        let replacement = mutationSession("alpha", project: "replacement")
        let started = expectation(description: "The batch belongs to the previous connection")
        let client = MutationClient(
            [.success("thread/delete", .object([:]))],
            suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [first, second]
        store.navigation = .project(first.projectPath)
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let batch = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 2)
        await store.shutdown()
        store.sessions = [replacement]
        store.preferences.favoriteSessions = [replacement.id]
        store.warnings = ["replacement-warning"]
        let revision = store.refreshRevision

        await client.release(1)
        await batch.value

        XCTAssertEqual(store.sessions, [replacement])
        XCTAssertEqual(store.preferences.favoriteSessions, [replacement.id])
        XCTAssertEqual(store.warnings, ["replacement-warning"])
        XCTAssertEqual(store.refreshRevision, revision)
        XCTAssertFalse(store.isDeletingSession)
        XCTAssertNil(store.deletionProgressText)
        XCTAssertNil(store.sessionDeletionRecovery)
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.toast)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
    }

    @MainActor
    func testCancellingBatchConfirmationDoesNotSendRequestsOrChangeFavorites() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let first = mutationSession("alpha")
        let second = mutationSession("bravo")
        let client = MutationClient([])
        let store = fixture.store(client)
        store.sessions = [first, second]
        store.navigation = .project(first.projectPath)
        store.preferences.favoriteSessions = [first.id]
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()
        XCTAssertEqual(store.pendingSessionDeletion?.sessions.count, 2)

        store.dismissAlert()

        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertEqual(store.sessions, [first, second])
        XCTAssertEqual(store.preferences.favoriteSessions, [first.id])
        XCTAssertFalse(store.isDeletingSession)
        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
    }

    @MainActor
    func testDisconnectDuringBatchRefreshRetainsConfirmedAndRejectedOutcomes() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let deleted = mutationSession("alpha")
        let rejected = mutationSession("bravo")
        let started = expectation(description: "Batch results are known while their refresh waits")
        let client = MutationClient(
            [
                .success("thread/delete", .object([:])),
                .failure("thread/delete", AppServerFailure(code: -32600, message: "Thread is busy")),
                .success("thread/list", mutationThreads([rejected])),
                .success("thread/list", mutationThreads([])),
            ], suspendedCalls: [3], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [deleted, rejected]
        store.navigation = .project(deleted.projectPath)
        store.preferences.favoriteSessions = [deleted.id, rejected.id]
        store.toggleBatchSelectionMode()
        store.selectAllVisibleSessions()
        store.requestBatchSessionDeletion()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let batch = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 2)

        store.receive(
            AppServerNotification(
                method: "connection/closed", params: .object(["message": .string("Synthetic disconnect")])))

        XCTAssertFalse(store.isDeletingSession)
        XCTAssertEqual(store.sessionDeletionRecovery, .deletedNeedsRefresh)
        XCTAssertTrue(store.errorMessage?.contains("删除 1") == true)
        XCTAssertTrue(store.errorMessage?.contains("失败 1") == true)
        XCTAssertTrue(store.errorMessage?.contains("Thread is busy") == true)
        XCTAssertEqual(store.sessions.map(\.id), [rejected.id])
        XCTAssertEqual(store.preferences.favoriteSessions, [rejected.id])
        let failureMessage = store.errorMessage
        let revision = store.refreshRevision
        await client.release(3)
        await batch.value

        XCTAssertEqual(store.errorMessage, failureMessage)
        XCTAssertEqual(store.refreshRevision, revision)
        XCTAssertEqual(store.sessions.map(\.id), [rejected.id])
        XCTAssertNil(store.toast)
        XCTAssertNil(store.lastRefreshed)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/delete", "thread/list", "thread/list"])
    }
}
