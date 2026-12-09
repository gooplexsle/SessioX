import AppKit
import CodexSessionsCore
import XCTest

@testable import CodexSessions

final class DeletionInteractionTests: XCTestCase {
    @MainActor
    func testConfirmationDoesNotAcquireOperationLock() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([])
        let store = fixture.store(client)
        let target = interactionSession("target", fixture: fixture)
        store.sessions = [target]
        store.selectedSessionID = target.id

        store.requestSessionDeletion(target)

        XCTAssertNotNil(store.pendingSessionDeletion)
        XCTAssertFalse(store.isDeletionInteractionLocked)
        store.dismissAlert()
        store.toggleFavorite(target)
        XCTAssertTrue(store.preferences.favoriteSessions.contains(target.id))
        XCTAssertFalse(store.isDeletionInteractionLocked)
        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
    }

    @MainActor
    func testDeletionBlocksActionsUntilFinalListCompletes() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let target = interactionSession("target", fixture: fixture)
        let survivor = interactionSession("survivor", fixture: fixture)
        let deleteStarted = expectation(description: "Delete awaits its reply")
        let listStarted = expectation(description: "Final archived list awaits its reply")
        let client = MutationClient(
            [
                .success("thread/delete", .object([:])),
                .success("thread/list", mutationThreads([survivor])),
                .success("thread/list", mutationThreads([])),
            ], suspendedCalls: [1, 3],
            didSuspend: { call in
                if call == 1 { deleteStarted.fulfill() }
                if call == 3 { listStarted.fulfill() }
            })
        let store = fixture.store(client)
        store.sessions = [target, survivor]
        store.navigation = .project(target.projectPath)
        store.selectedSessionID = target.id
        store.preferences.favoriteSessions = [target.id, survivor.id]
        store.preferences.favoriteProjects = [target.projectPath]
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let operation = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [deleteStarted], timeout: 2)

        await assertActionsAreBlocked(store, target: target, fixture: fixture)
        let pendingDeleteCalls = await client.calls()
        XCTAssertEqual(pendingDeleteCalls.map(\.method), ["thread/delete"])
        await client.release(1)
        await fulfillment(of: [listStarted], timeout: 2)

        XCTAssertEqual(store.selectedSessionID, survivor.id)
        XCTAssertEqual(store.sessions.map(\.id), [survivor.id])
        await assertActionsAreBlocked(store, target: survivor, fixture: fixture)
        await client.release(3)
        await operation.value

        XCTAssertFalse(store.isDeletionInteractionLocked)
        XCTAssertNil(store.deletionProgressText)
        XCTAssertNil(store.errorMessage)
        store.toggleFavorite(survivor)
        XCTAssertFalse(store.preferences.favoriteSessions.contains(survivor.id))
        store.navigate(.scope(.starred))
        XCTAssertEqual(store.navigation, .scope(.starred))
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete", "thread/list", "thread/list"])
    }

    @MainActor
    func testRejectedAndUnknownOutcomesReleaseLock() async throws {
        let responses: [MutationClient.Step] = [
            .failure("thread/delete", AppServerFailure(code: -32600, message: "Synthetic rejection")),
            .failure("thread/delete", AppServerFailure(message: "Synthetic lost reply")),
            .success("thread/delete", .null),
        ]
        for response in responses {
            let fixture = try MutationFixture()
            defer { fixture.remove() }
            let started = expectation(description: "Synthetic outcome is held")
            let client = MutationClient([response], suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
            let store = fixture.store(client)
            let target = interactionSession("target", fixture: fixture)
            store.sessions = [target]
            store.selectedSessionID = target.id
            store.requestSessionDeletion(target)
            let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
            let operation = Task { await store.confirmSessionDeletion(confirmation) }
            await fulfillment(of: [started], timeout: 2)
            XCTAssertTrue(store.isDeletionInteractionLocked)

            await client.release(1)
            await operation.value

            XCTAssertFalse(store.isDeletionInteractionLocked)
            XCTAssertNil(store.deletionProgressText)
            XCTAssertNotNil(store.errorMessage)
            XCTAssertEqual(store.sessions, [target])
            store.dismissAlert()
            store.toggleFavorite(target)
            XCTAssertTrue(store.preferences.favoriteSessions.contains(target.id))
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), ["thread/delete"])
        }
    }

    @MainActor
    func testRecoveryBlocksActionsAndReleasesLockOnSuccessOrFailure() async throws {
        for succeeds in [true, false] {
            let fixture = try MutationFixture()
            defer { fixture.remove() }
            let target = interactionSession("target", fixture: fixture)
            let started = expectation(description: "Recovery list awaits its reply")
            let recoverySteps: [MutationClient.Step] =
                succeeds
                ? [.success("thread/list", mutationThreads([target])), .success("thread/list", mutationThreads([]))]
                : [.failure("thread/list", AppServerFailure(message: "Synthetic recovery failure"))]
            let client = MutationClient(
                [
                    .failure("thread/delete", AppServerFailure(message: "Synthetic lost reply"))
                ] + recoverySteps, suspendedCalls: [2], didSuspend: { _ in started.fulfill() })
            let store = fixture.store(client)
            store.sessions = [target]
            store.navigation = .project(target.projectPath)
            store.selectedSessionID = target.id
            store.requestSessionDeletion(target)
            await store.confirmSessionDeletion(try XCTUnwrap(store.pendingSessionDeletion))
            XCTAssertFalse(store.isDeletionInteractionLocked)
            store.dismissAlert()
            let recovery = Task { await store.refreshAfterSessionDeletion() }
            await fulfillment(of: [started], timeout: 2)

            XCTAssertTrue(store.isRefreshingAfterDeletion)
            await assertActionsAreBlocked(store, target: target, fixture: fixture)
            await client.release(2)
            await recovery.value

            XCTAssertFalse(store.isDeletionInteractionLocked)
            XCTAssertNil(store.deletionProgressText)
            XCTAssertEqual(store.errorMessage == nil, succeeds)
            XCTAssertEqual(store.sessionDeletionRecovery == nil, succeeds)
            store.dismissAlert()
            store.navigate(.scope(.all))
            XCTAssertEqual(store.navigation, .scope(.all))
            let calls = await client.calls()
            XCTAssertEqual(
                calls.map(\.method),
                succeeds
                    ? ["thread/delete", "thread/list", "thread/list"]
                    : ["thread/delete", "thread/list"])
        }
    }

    @MainActor
    func testConnectionCloseReleasesLockAndLateReplyCannotRestoreIt() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let started = expectation(description: "Delete awaits a disconnected server")
        let client = MutationClient(
            [.success("thread/delete", .object([:]))],
            suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        let target = interactionSession("target", fixture: fixture)
        store.sessions = [target]
        store.selectedSessionID = target.id
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let operation = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(store.isDeletionInteractionLocked)

        store.receive(
            AppServerNotification(
                method: "connection/closed",
                params: .object([
                    "message": .string("Synthetic disconnect")
                ])))

        XCTAssertFalse(store.isDeletionInteractionLocked)
        XCTAssertNil(store.deletionProgressText)
        XCTAssertEqual(store.sessionDeletionRecovery, .outcomeUnknown)
        await client.release(1)
        await operation.value
        XCTAssertFalse(store.isDeletionInteractionLocked)
        XCTAssertEqual(store.sessions.map(\.id), [target.id])
        XCTAssertNotNil(store.errorMessage)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
    }

    @MainActor
    private func assertActionsAreBlocked(
        _ store: AppStore, target: SessionRecord, fixture: MutationFixture,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        XCTAssertTrue(store.isDeletionInteractionLocked, file: file, line: line)
        let navigation = store.navigation
        let selectedID = store.selectedSessionID
        let search = store.search
        let favorites = store.preferences.favoriteSessions
        let favoriteProjects = store.preferences.favoriteProjects
        let appearance = store.preferences.appearance
        let terminal = store.preferences.terminal
        let clipboardRevision = NSPasteboard.general.changeCount
        let savedPreferences = try? Data(contentsOf: fixture.preferencesURL)
        let missingPath = fixture.directory.appendingPathComponent("nonexistent-project").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingPath), file: file, line: line)

        store.navigate(.scope(.starred))
        store.toggleFavorite(target)
        store.toggleProjectFavorite(target.projectPath)
        store.copy("Synthetic blocked copy")
        store.copyResumeCommand(target)
        store.revealProject(missingPath)
        store.resume(target)
        store.openTerminal(missingPath)
        store.newSession()
        store.exportTranscript()
        store.requestSessionDeletion(target)
        await store.setSessionArchived(target, archived: true)
        await store.refresh()
        store.setAppearance(.dark)
        await store.applySettings(
            home: store.preferences.codexHomePath,
            executable: store.preferences.codexExecutablePath,
            showSubagents: store.preferences.showSubagents,
            terminal: .terminal)
        let delegate = ApplicationDelegate()
        delegate.store = store
        XCTAssertEqual(
            delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel, file: file, line: line)

        XCTAssertEqual(store.navigation, navigation, file: file, line: line)
        XCTAssertEqual(store.selectedSessionID, selectedID, file: file, line: line)
        XCTAssertEqual(store.search, search, file: file, line: line)
        XCTAssertEqual(store.preferences.favoriteSessions, favorites, file: file, line: line)
        XCTAssertEqual(store.preferences.favoriteProjects, favoriteProjects, file: file, line: line)
        XCTAssertEqual(store.preferences.appearance, appearance, file: file, line: line)
        XCTAssertEqual(store.preferences.terminal, terminal, file: file, line: line)
        XCTAssertEqual(NSPasteboard.general.changeCount, clipboardRevision, file: file, line: line)
        XCTAssertEqual(try? Data(contentsOf: fixture.preferencesURL), savedPreferences, file: file, line: line)
        XCTAssertNil(store.pendingSessionDeletion, file: file, line: line)
        XCTAssertNil(store.errorMessage, file: file, line: line)
        XCTAssertNil(store.toast, file: file, line: line)
        XCTAssertFalse(store.isLaunching, file: file, line: line)
        XCTAssertTrue(store.isDeletionInteractionLocked, file: file, line: line)
    }

    private func interactionSession(_ identifier: String, fixture: MutationFixture) -> SessionRecord {
        SessionRecord(
            id: identifier, projectPath: fixture.directory.appendingPathComponent("nonexistent-project").path,
            title: identifier, createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2), historyMode: "paginated")
    }
}
