import AppKit
import CodexSessionsCore
import XCTest

@testable import CodexSessions

final class AppearanceTests: XCTestCase {
    @MainActor
    func testAppearanceChangesPersistImmediatelyAndRestoreOnReopen() throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let store = fixture.store(MutationClient([]))

        let appearances: [(AppAppearance, NSAppearance.Name?)] = [(.dark, .darkAqua), (.light, .aqua), (.system, nil)]
        for (appearance, expectedName) in appearances {
            store.setAppearance(appearance)

            XCTAssertEqual(store.appearance, appearance)
            XCTAssertEqual(try PreferencesFile(url: fixture.preferencesURL).load().appearance, appearance.rawValue)
            let reopenedStore = fixture.store(MutationClient([]))
            XCTAssertEqual(reopenedStore.appearance, appearance)
            XCTAssertEqual(reopenedStore.appearance.nativeAppearance?.name, expectedName)
        }
    }

    @MainActor
    func testLegacyPreferencesDefaultToFollowingSystemWithoutRewritingFile() throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let legacy = Data("{}".utf8)
        try legacy.write(to: fixture.preferencesURL)

        let store = fixture.store(MutationClient([]))

        XCTAssertEqual(store.appearance, .system)
        XCTAssertEqual(store.preferences.appearance, "system")
        XCTAssertNil(store.appearance.nativeAppearance)
        XCTAssertEqual(try Data(contentsOf: fixture.preferencesURL), legacy)
    }

    @MainActor
    func testUnknownSavedAppearanceFallsBackToFollowingSystem() throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let unknown = Data("{\"appearance\":\"midnight\"}".utf8)
        try unknown.write(to: fixture.preferencesURL)

        let store = fixture.store(MutationClient([]))

        XCTAssertEqual(store.appearance, .system)
        XCTAssertEqual(store.preferences.appearance, "system")
        XCTAssertNil(store.appearance.nativeAppearance)
        XCTAssertEqual(try Data(contentsOf: fixture.preferencesURL), unknown)
    }

    @MainActor
    func testSavingOtherSettingsKeepsMostRecentAppearance() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let client = MutationClient([])
        let store = fixture.store(client)
        store.setAppearance(.dark)
        store.setAppearance(.light)

        await store.applySettings(home: "", executable: "", showSubagents: false, terminal: .iterm2)

        XCTAssertEqual(store.appearance, .light)
        XCTAssertEqual(store.preferences.terminal, .iterm2)
        let saved = try PreferencesFile(url: fixture.preferencesURL).load()
        XCTAssertEqual(saved.appearance, "light")
        XCTAssertEqual(saved.terminal, .iterm2)
        let calls = await client.calls()
        XCTAssertTrue(calls.isEmpty)
        await store.shutdown()
    }

    @MainActor
    func testOrdinaryStoreAndUnlaunchedDelegateDoNotChangeApplicationAppearance() throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        var preferences = AppPreferences()
        preferences.appearance = "dark"
        try PreferencesFile(url: fixture.preferencesURL).save(preferences)
        let application = NSApplication.shared
        let originalAppearance = application.appearance?.name

        let store = fixture.store(MutationClient([]))
        let delegate = ApplicationDelegate()
        delegate.store = store
        store.setAppearance(.light)

        XCTAssertEqual(store.appearance, .light)
        XCTAssertEqual(application.appearance?.name, originalAppearance)
    }

    @MainActor
    func testDemoAppearanceChangesWithoutSavingPreferences() throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let original = Data("{\"appearance\":\"light\"}".utf8)
        try original.write(to: fixture.preferencesURL)
        let store = AppStore(preferencesURL: fixture.preferencesURL, demo: true)

        store.setAppearance(.dark)

        XCTAssertEqual(store.appearance, .dark)
        XCTAssertEqual(try Data(contentsOf: fixture.preferencesURL), original)
    }
}
