import AppKit
import CodexSessionsCore
import XCTest

@testable import CodexSessions

final class AttachedThreadDeletionTests: XCTestCase {
    @MainActor
    func testOnlyExactOfficialAttachedErrorIdentifiesValidUUID() {
        XCTAssertEqual(AppStore.blockingAttachedThreadID(from: attachedFailure()), attachedID)
        let invalid: [AppServerFailure] = [
            AppServerFailure(code: -32000, message: attachedMessage),
            AppServerFailure(message: attachedMessage),
            AppServerFailure(code: -32600, message: "prefix " + attachedMessage),
            AppServerFailure(code: -32600, message: attachedMessage + "\n"),
            AppServerFailure(code: -32600, message: attachedMessage + "."),
            AppServerFailure(
                code: -32600, message: attachedMessage.replacingOccurrences(of: attachedID, with: "not-a-uuid")),
            AppServerFailure(code: -32600, message: "Thread has a live internal worker"),
        ]
        for failure in invalid { XCTAssertNil(AppStore.blockingAttachedThreadID(from: failure), failure.message) }
    }

    @MainActor
    func testRejectionPreservesOriginalErrorAndDoesNotReadOrDeleteDependency() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([.failure("thread/delete", attachedFailure())])
        let store = fixture.store(client)
        let original = mutationSession("original")

        try await rejectOriginal(store, original: original)

        XCTAssertEqual(store.sessions, [original])
        XCTAssertFalse(store.isDeletionInteractionLocked)
        XCTAssertTrue(store.errorMessage?.contains(attachedMessage) == true)
        XCTAssertEqual(store.attachedThreadDeletionDetails?.blockingThreadIDs, [attachedID])
        XCTAssertFalse(store.isAttachedThreadDetailsPresented)
        XCTAssertFalse(store.canDeleteAttachedThread(id: attachedID))
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
        XCTAssertEqual(calls.first?.params["threadId"], .string(original.id))
    }

    @MainActor
    func testViewingAndRefreshingMetadataNeverDeletesOrInsertsHiddenThread() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([
            .failure("thread/delete", attachedFailure()),
            .success("thread/read", metadataResponse()), .success("thread/read", metadataResponse()),
        ])
        let store = fixture.store(client)
        let original = mutationSession("original")
        try await rejectOriginal(store, original: original)
        let details = try XCTUnwrap(store.attachedThreadDeletionDetails)

        store.dismissAlertPresentation()
        store.presentAttachedThreadDetails(details)
        await store.loadAttachedThreadMetadata()
        await store.loadAttachedThreadMetadata()

        XCTAssertEqual(store.sessions, [original])
        XCTAssertTrue(store.canDeleteAttachedThread(id: attachedID))
        XCTAssertEqual(store.attachedThreadDeletionDetails?.metadata[attachedID]?.title, "Hidden attached session")
        XCTAssertNil(store.attachedThreadDeletionDetails?.metadata[attachedID]?.isArchived)
        XCTAssertEqual(store.attachedThreadDeletionDetails?.message, details.message)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/read", "thread/read"])
        XCTAssertTrue(
            calls.dropFirst().allSatisfy {
                $0.params == .object(["threadId": .string(attachedID), "includeTurns": .bool(false)])
            })
        store.dismissAttachedThreadDetails()
        store.attachedThreadDetailsDidDismiss()
        XCTAssertNil(store.attachedThreadDeletionDetails)
        XCTAssertNil(store.pendingSessionDeletion)
    }

    @MainActor
    func testFailedMetadataKeepsOriginalErrorAndBlockingIDWithoutDeletionAuthorization() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([
            .failure("thread/delete", attachedFailure()),
            .failure("thread/read", AppServerFailure(code: -32600, message: "Synthetic read failure")),
        ])
        let store = fixture.store(client)
        try await rejectOriginal(store)
        let details = try XCTUnwrap(store.attachedThreadDeletionDetails)
        store.presentAttachedThreadDetails(details)

        await store.loadAttachedThreadMetadata()
        store.requestAttachedThreadDeletion(id: attachedID)

        XCTAssertEqual(store.attachedThreadDeletionDetails?.blockingThreadIDs, [attachedID])
        XCTAssertTrue(store.attachedThreadDeletionDetails?.message.contains(attachedMessage) == true)
        XCTAssertEqual(store.attachedThreadDeletionDetails?.metadataErrors[attachedID], "Synthetic read failure")
        XCTAssertFalse(store.canDeleteAttachedThread(id: attachedID))
        XCTAssertTrue(store.isAttachedThreadDetailsPresented)
        XCTAssertNil(store.pendingSessionDeletion)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/read"])
    }

    @MainActor
    func testSeparateAttachedConfirmationDeletesOnlyInspectedIDAfterSheetDismisses() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let original = mutationSession("original")
        let client = MutationClient([
            .failure("thread/delete", attachedFailure()), .success("thread/read", metadataResponse()),
            .success("thread/delete", .object([:])),
            .success("thread/list", mutationThreads([original])), .success("thread/list", mutationThreads([])),
        ])
        let store = fixture.store(client)
        try await rejectOriginal(store, original: original)
        store.presentAttachedThreadDetails(try XCTUnwrap(store.attachedThreadDeletionDetails))
        await store.loadAttachedThreadMetadata()

        store.requestAttachedThreadDeletion(id: attachedID)

        XCTAssertFalse(store.isAttachedThreadDetailsPresented)
        XCTAssertNil(store.pendingSessionDeletion, "The confirmation waits for the real sheet dismissal callback")
        let beforeConfirmation = await client.calls()
        XCTAssertEqual(beforeConfirmation.map(\.method), ["thread/delete", "thread/read"])
        store.attachedThreadDetailsDidDismiss()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        XCTAssertTrue(confirmation.isAttachedThread)
        XCTAssertEqual(confirmation.session.id, attachedID)
        XCTAssertNil(confirmation.session.isArchived)
        store.dismissAlertPresentation()

        await store.confirmSessionDeletion(confirmation)
        await store.confirmSessionDeletion(confirmation)

        XCTAssertEqual(store.sessions, [original])
        XCTAssertNil(store.errorMessage)
        XCTAssertFalse(store.isDeletionInteractionLocked)
        XCTAssertTrue(store.toast?.contains("可再次删除原会话") == true)
        let calls = await client.calls()
        XCTAssertEqual(
            calls.map(\.method), ["thread/delete", "thread/read", "thread/delete", "thread/list", "thread/list"])
        XCTAssertEqual(
            calls.filter { $0.method == "thread/delete" }.map { $0.params["threadId"] },
            [.string(original.id), .string(attachedID)])
    }

    @MainActor
    func testCancellingAttachedConfirmationRevokesCapturedRequest() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([
            .failure("thread/delete", attachedFailure()), .success("thread/read", metadataResponse()),
        ])
        let store = fixture.store(client)
        try await rejectOriginal(store)
        store.presentAttachedThreadDetails(try XCTUnwrap(store.attachedThreadDeletionDetails))
        await store.loadAttachedThreadMetadata()
        store.requestAttachedThreadDeletion(id: attachedID)
        store.attachedThreadDetailsDidDismiss()
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)

        store.dismissAlert()
        await store.confirmSessionDeletion(confirmation)

        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertNil(store.attachedThreadDeletionDetails)
        XCTAssertFalse(store.isDeletionInteractionLocked)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/read"])
    }

    @MainActor
    func testUninspectedAndForgedAttachedTargetsCannotBeDeleted() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([
            .failure("thread/delete", attachedFailure()), .success("thread/read", metadataResponse()),
        ])
        let store = fixture.store(client)
        try await rejectOriginal(store)
        let details = try XCTUnwrap(store.attachedThreadDeletionDetails)
        store.presentAttachedThreadDetails(details)
        store.requestAttachedThreadDeletion(id: attachedID)
        XCTAssertNil(store.pendingSessionDeletion)
        XCTAssertTrue(store.isAttachedThreadDetailsPresented)
        await store.loadAttachedThreadMetadata()
        let unrelated = ThreadMetadata(session: mutationSession("unrelated-hidden-thread"))
        let forged = SessionDeletionRequest(
            attachedThread: unrelated, detailsID: details.id, connectionID: details.connectionID)

        store.requestAttachedThreadDeletion(id: unrelated.id)
        await store.confirmSessionDeletion(forged)

        XCTAssertNil(store.pendingSessionDeletion)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/read"])
    }

    @MainActor
    func testConnectionChangeClearsMetadataAndRejectsOldConfirmation() async throws {
        for shutdown in [true, false] {
            let fixture = try MutationFixture()
            defer { fixture.remove() }
            let client = MutationClient([
                .failure("thread/delete", attachedFailure()), .success("thread/read", metadataResponse()),
            ])
            let store = fixture.store(client)
            try await rejectOriginal(store)
            let details = try XCTUnwrap(store.attachedThreadDeletionDetails)
            store.presentAttachedThreadDetails(details)
            await store.loadAttachedThreadMetadata()
            store.requestAttachedThreadDeletion(id: attachedID)
            store.attachedThreadDetailsDidDismiss()
            let confirmation = try XCTUnwrap(store.pendingSessionDeletion)

            if shutdown {
                await store.shutdown()
            } else {
                store.receive(
                    AppServerNotification(
                        method: "connection/closed", params: .object(["message": .string("Synthetic disconnect")])))
            }
            store.presentAttachedThreadDetails(details)
            await store.confirmSessionDeletion(confirmation)

            XCTAssertNil(store.attachedThreadDeletionDetails)
            XCTAssertFalse(store.isAttachedThreadDetailsPresented)
            XCTAssertNil(store.pendingSessionDeletion)
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/read"])
        }
    }

    @MainActor
    func testLateMetadataAfterShutdownCannotRestoreDetails() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let started = expectation(description: "Metadata request is pending")
        let client = MutationClient(
            [
                .failure("thread/delete", attachedFailure()), .success("thread/read", metadataResponse()),
            ], suspendedCalls: [2], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        try await rejectOriginal(store)
        store.presentAttachedThreadDetails(try XCTUnwrap(store.attachedThreadDeletionDetails))
        let read = Task { await store.loadAttachedThreadMetadata() }
        await fulfillment(of: [started], timeout: 2)

        await store.shutdown()
        await client.release(2)
        await read.value

        XCTAssertNil(store.attachedThreadDeletionDetails)
        XCTAssertFalse(store.isLoadingAttachedThreadMetadata)
        XCTAssertFalse(store.isAttachedThreadDetailsPresented)
        XCTAssertNil(store.pendingSessionDeletion)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/read"])
    }

    @MainActor
    func testOrdinaryErrorIsUnchangedAndHasNoAttachedActions() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([
            .failure("thread/delete", AppServerFailure(code: -32600, message: "Synthetic ordinary rejection"))
        ])
        let store = fixture.store(client)
        try await rejectOriginal(store)

        XCTAssertEqual(store.errorMessage, "删除会话失败：original：Synthetic ordinary rejection")
        XCTAssertNil(store.attachedThreadDeletionDetails)
        XCTAssertFalse(store.isDeletionInteractionLocked)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
    }

    private let attachedID = "019b0000-0000-7000-8000-000000000001"
    private var attachedMessage: String {
        "cannot delete thread while attached thread \(attachedID) exists; delete the attached thread first"
    }

    private func attachedFailure() -> AppServerFailure { AppServerFailure(code: -32600, message: attachedMessage) }

    private func metadataResponse() -> JSONValue {
        .object([
            "thread": .object([
                "id": .string(attachedID), "cwd": .string("/tmp/codex-attached-tests/hidden-project"),
                "name": .string("Hidden attached session"), "createdAt": .number(1000), "updatedAt": .number(2000),
            ])
        ])
    }

    @MainActor
    private func rejectOriginal(_ store: AppStore, original: SessionRecord = mutationSession("original")) async throws {
        store.sessions = [original]
        store.selectedSessionID = original.id
        store.requestSessionDeletion(original)
        await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
    }
}
