import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class AppLanguageTests: XCTestCase {
    @MainActor
    func testLanguageLoadsAndPersistsWithoutResettingSessionState() throws {
        let previousLanguage = L10n.language
        defer { L10n.setLanguage(previousLanguage) }
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        var preferences = AppPreferences()
        preferences.language = .english
        try PreferencesFile(url: fixture.preferencesURL).save(preferences)
        let store = fixture.store(MutationClient([]))
        XCTAssertEqual(store.language, .english)
        XCTAssertEqual(L10n.language, .english)
        let target = mutationSession("language-target")
        store.sessions = [target]
        store.navigation = .project(target.projectPath)
        store.selectedSessionID = target.id
        store.search = "language search"
        store.includeTools = true
        store.transcript = Transcript(messages: [SessionMessage(id: "message", role: .user, text: "Original message")])

        store.setLanguage(.simplifiedChinese)

        XCTAssertEqual(store.language, .simplifiedChinese)
        XCTAssertEqual(L10n.language, .simplifiedChinese)
        XCTAssertEqual(try PreferencesFile(url: fixture.preferencesURL).load().language, .simplifiedChinese)
        XCTAssertEqual(store.sessions, [target])
        XCTAssertEqual(store.navigation, .project(target.projectPath))
        XCTAssertEqual(store.selectedSessionID, target.id)
        XCTAssertEqual(store.search, "language search")
        XCTAssertTrue(store.includeTools)
        XCTAssertEqual(store.transcript.messages.map(\.text), ["Original message"])
        let reopened = fixture.store(MutationClient([]))
        XCTAssertEqual(reopened.language, .simplifiedChinese)
        XCTAssertEqual(L10n.language, .simplifiedChinese)
        reopened.setLanguage(.system)
        XCTAssertEqual(try PreferencesFile(url: fixture.preferencesURL).load().language, .system)
        XCTAssertEqual(L10n.language, .system)
    }

    @MainActor
    func testChoosingCurrentLanguageDoesNotRewritePreferences() throws {
        let previousLanguage = L10n.language
        defer { L10n.setLanguage(previousLanguage) }
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let store = fixture.store(MutationClient([]))

        store.setLanguage(.system)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.preferencesURL.path))
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testDemoLanguageChangesRemainInMemory() throws {
        let previousLanguage = L10n.language
        defer { L10n.setLanguage(previousLanguage) }
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        var preferences = AppPreferences()
        preferences.language = .simplifiedChinese
        try PreferencesFile(url: fixture.preferencesURL).save(preferences)
        let originalData = try Data(contentsOf: fixture.preferencesURL)
        let store = AppStore(preferencesURL: fixture.preferencesURL, demo: true)

        store.setLanguage(.english)

        XCTAssertEqual(store.language, .english)
        XCTAssertEqual(L10n.language, .english)
        XCTAssertEqual(try Data(contentsOf: fixture.preferencesURL), originalData)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testDeletionPreventsLanguageChangeUntilOperationCompletes() async throws {
        let previousLanguage = L10n.language
        defer { L10n.setLanguage(previousLanguage) }
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let started = expectation(description: "Deletion awaits its reply")
        let client = MutationClient(
            [.failure("thread/delete", AppServerFailure(code: -32600, message: "Synthetic rejection"))],
            suspendedCalls: [1], didSuspend: { _ in started.fulfill() })
        let store = fixture.store(client)
        let target = mutationSession("language-deletion")
        store.sessions = [target]
        store.selectedSessionID = target.id
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let operation = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(store.isDeletionInteractionLocked)
        let originalPreferences = try? Data(contentsOf: fixture.preferencesURL)

        store.setLanguage(.english)

        XCTAssertEqual(store.language, .system)
        XCTAssertEqual(L10n.language, .system)
        XCTAssertEqual(try? Data(contentsOf: fixture.preferencesURL), originalPreferences)
        await client.release(1)
        await operation.value
        XCTAssertFalse(store.isDeletionInteractionLocked)
        store.setLanguage(.english)
        XCTAssertEqual(store.language, .english)
        XCTAssertEqual(L10n.language, .english)
    }
}
