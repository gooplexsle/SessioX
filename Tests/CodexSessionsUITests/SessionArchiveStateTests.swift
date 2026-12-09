import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class SessionArchiveStateTests: XCTestCase {
    @MainActor
    func testArchiveAndUnarchiveUseOfficialRequestsAndSerializeMutations() async throws {
        for archived in [true, false] {
            let fixture = try MutationFixture()
            defer { fixture.remove() }
            let target = mutationSession("target", archived: !archived)
            let child = mutationSession("child", subagent: true)
            let method = archived ? "thread/archive" : "thread/unarchive"
            let result: JSONValue = archived ? .object([:]) : .object(["thread": mutationThread(target)])
            let started = expectation(description: method + " is suspended before its reply")
            let client = MutationClient(
                [
                    .success(method, result),
                    .success("thread/list", mutationThreads(archived ? [child] : [target, child])),
                    .success("thread/list", mutationThreads(archived ? [target] : [])),
                ], suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
            let store = fixture.store(client)
            store.preferences.showSubagents = true
            store.sessions = [target, child]
            store.navigation = .project(target.projectPath)
            store.showArchivedInProject = target.isArchived
            store.selectedSessionID = target.id
            store.preferences.favoriteSessions = [target.id, child.id]
            let operation = Task { await store.setSessionArchived(target, archived: archived) }
            await fulfillment(of: [started], timeout: 2)

            XCTAssertEqual(store.archivingSessionID, target.id)
            XCTAssertEqual(store.isRestoringSession, !archived)
            XCTAssertTrue(store.isMutatingSession)
            XCTAssertFalse(store.canArchiveSession)
            XCTAssertFalse(store.canDeleteSession)
            XCTAssertFalse(store.canBatchSelect)
            await store.setSessionArchived(target, archived: archived)
            store.requestSessionDeletion(target)
            await store.refresh()
            XCTAssertNil(store.pendingSessionDeletion)
            let pendingCalls = await client.calls()
            XCTAssertEqual(pendingCalls.map(\.method), [method])
            await client.release(1)
            await operation.value

            XCTAssertEqual(store.sessions.first { $0.id == target.id }?.isArchived, archived)
            XCTAssertEqual(store.sessions.first { $0.id == child.id }?.isArchived, false)
            XCTAssertEqual(store.preferences.favoriteSessions, [target.id, child.id])
            XCTAssertNil(store.archivingSessionID)
            XCTAssertFalse(store.isRestoringSession)
            XCTAssertFalse(store.isMutatingSession)
            XCTAssertNil(store.errorMessage)
            XCTAssertNotNil(store.toast)
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), [method, "thread/list", "thread/list"])
            XCTAssertEqual(calls[0].params, .object(["threadId": .string(target.id)]))
            XCTAssertEqual(calls[1].params["archived"], .bool(false))
            XCTAssertEqual(calls[2].params["archived"], .bool(true))
        }
    }

    @MainActor
    func testArchiveChangesOnlyTargetAndActuallyNotifiedDescendants() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let parent = mutationSession("parent")
        let notifiedChild = mutationSession("notified-child", subagent: true)
        let untouchedChild = mutationSession("untouched-child", subagent: true)
        let started = expectation(description: "Archive succeeded and its refresh is suspended")
        let client = MutationClient(
            [
                .success("thread/archive", .object([:])),
                .success("thread/list", mutationThreads([notifiedChild, untouchedChild])),
                .success("thread/list", mutationThreads([parent])),
            ], suspendedCalls: [2], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.preferences.showSubagents = true
        store.sessions = [parent, notifiedChild, untouchedChild]
        let archive = Task { await store.setSessionArchived(parent, archived: true) }
        await fulfillment(of: [started], timeout: 2)

        XCTAssertEqual(store.sessions.first { $0.id == parent.id }?.isArchived, true)
        XCTAssertEqual(store.sessions.first { $0.id == notifiedChild.id }?.isArchived, false)
        XCTAssertEqual(store.sessions.first { $0.id == untouchedChild.id }?.isArchived, false)
        store.receive(mutationNotification("thread/archived", notifiedChild.id))
        XCTAssertEqual(store.sessions.first { $0.id == notifiedChild.id }?.isArchived, true)
        await client.release(2)
        await archive.value

        XCTAssertEqual(store.sessions.first { $0.id == parent.id }?.isArchived, true)
        XCTAssertEqual(store.sessions.first { $0.id == notifiedChild.id }?.isArchived, true)
        XCTAssertEqual(store.sessions.first { $0.id == untouchedChild.id }?.isArchived, false)
        XCTAssertNil(store.errorMessage)
        let calls = await client.calls()
        XCTAssertEqual(
            calls.filter { $0.method == "thread/archive" }.map { $0.params["threadId"] }, [.string(parent.id)])
    }

    @MainActor
    func testArchiveRefreshFailurePreservesAcknowledgedStateAndReportsRefreshProblem() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("target")
        let child = mutationSession("child", subagent: true)
        let client = MutationClient([
            .success("thread/archive", .object([:])),
            .failure("thread/list", AppServerFailure(message: "List temporarily unavailable")),
        ])
        let store = fixture.store(client)
        store.sessions = [target, child]
        store.preferences.favoriteSessions = [target.id, child.id]

        await store.setSessionArchived(target, archived: true)

        XCTAssertEqual(store.sessions.first { $0.id == target.id }?.isArchived, true)
        XCTAssertEqual(store.sessions.first { $0.id == child.id }?.isArchived, false)
        XCTAssertEqual(store.preferences.favoriteSessions, [target.id, child.id])
        XCTAssertTrue(store.errorMessage?.contains("归档") == true)
        XCTAssertTrue(store.errorMessage?.contains("刷新失败") == true)
        XCTAssertNil(store.toast)
        XCTAssertFalse(store.isMutatingSession)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/archive", "thread/list"])
    }

    @MainActor
    func testUncertainArchiveAndUnarchivePreserveStateWithoutRefreshOrRetry() async throws {
        for archived in [true, false] {
            let method = archived ? "thread/archive" : "thread/unarchive"
            let uncertainResponses: [MutationClient.Step] = [
                .success(method, .null),
                .failure(method, AppServerFailure(message: "Connection closed before reply")),
            ]
            for response in uncertainResponses {
                let fixture = try MutationFixture()
                defer { fixture.remove() }
                let target = mutationSession("target", archived: !archived)
                let client = MutationClient([response])
                let store = fixture.store(client)
                store.sessions = [target]
                store.selectedSessionID = target.id
                store.preferences.favoriteSessions = [target.id]
                store.transcript = Transcript(messages: [
                    SessionMessage(id: "visible", role: .assistant, text: "Existing history")
                ])

                await store.setSessionArchived(target, archived: archived)

                XCTAssertEqual(store.sessions, [target])
                XCTAssertEqual(store.preferences.favoriteSessions, [target.id])
                XCTAssertEqual(store.transcript.messages.map(\.id), ["visible"])
                XCTAssertTrue(store.errorMessage?.contains("无法确认") == true)
                XCTAssertTrue(store.errorMessage?.contains("刷新") == true)
                XCTAssertFalse(store.isMutatingSession)
                XCTAssertNil(store.toast)
                let calls = await client.calls()
                XCTAssertEqual(calls.map(\.method), [method])
            }
        }
    }

    @MainActor
    func testOfficialArchiveRejectionPreservesSessionAndFavorites() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("busy")
        let client = MutationClient([
            .failure("thread/archive", AppServerFailure(code: -32600, message: "Thread has a live internal worker"))
        ])
        let store = fixture.store(client)
        store.sessions = [target]
        store.preferences.favoriteSessions = [target.id]

        await store.setSessionArchived(target, archived: true)

        XCTAssertEqual(store.sessions, [target])
        XCTAssertEqual(store.preferences.favoriteSessions, [target.id])
        XCTAssertTrue(store.errorMessage?.contains("Thread has a live internal worker") == true)
        XCTAssertFalse(store.errorMessage?.contains("无法确认") == true)
        XCTAssertFalse(store.isMutatingSession)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/archive"])
    }

    @MainActor
    func testDeletingArchivedSessionDoesNotUnarchiveItFirst() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("archived-target", archived: true)
        let client = MutationClient([
            .success("thread/delete", .object([:])),
            .success("thread/list", mutationThreads([])),
            .success("thread/list", mutationThreads([])),
        ])
        let store = fixture.store(client)
        store.sessions = [target]
        store.navigation = .scope(.archived)
        store.selectedSessionID = target.id
        store.requestSessionDeletion(target)

        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))

        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.errorMessage)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(calls[0].params, .object(["threadId": .string(target.id)]))
    }

    @MainActor
    func testShutdownIgnoresDelayedArchiveResult() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = mutationSession("same-id", project: "previous")
        let replacement = mutationSession("same-id", project: "replacement")
        let started = expectation(description: "Archive reply belongs to the previous connection")
        let client = MutationClient(
            [.success("thread/archive", .object([:]))],
            suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        store.sessions = [target]
        let archive = Task { await store.setSessionArchived(target, archived: true) }
        await fulfillment(of: [started], timeout: 2)
        await store.shutdown()
        store.sessions = [replacement]
        store.warnings = ["replacement-warning"]
        let revision = store.refreshRevision

        await client.release(1)
        await archive.value

        XCTAssertEqual(store.sessions, [replacement])
        XCTAssertEqual(store.warnings, ["replacement-warning"])
        XCTAssertEqual(store.refreshRevision, revision)
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.toast)
        XCTAssertFalse(store.isMutatingSession)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/archive"])
    }
}
