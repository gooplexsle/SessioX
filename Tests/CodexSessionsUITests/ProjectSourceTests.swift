import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class ProjectSourceTests: XCTestCase {
    @MainActor
    func testSuccessfulHistoryLoadReplacesStaleManualProjectSelection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ProjectSourceTest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        let legacy = Data(
            """
            {"addedProjects":["/tmp/codex-project-source/manual"],"favoriteProjects":["/tmp/codex-project-source/manual"],"selectedProject":"/tmp/codex-project-source/manual"}
            """.utf8)
        try legacy.write(to: preferencesURL)
        let client = ProjectHistoryClient(threads: [thread("history")])
        let store = AppStore(repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)
        XCTAssertEqual(store.selectedProject, "/tmp/codex-project-source/manual")
        XCTAssertTrue(store.projects.isEmpty)
        store.reconcileSelection()
        XCTAssertEqual(store.selectedProject, "/tmp/codex-project-source/manual")
        await store.refresh()
        XCTAssertEqual(store.projects.map(\.path), [ProjectPath.canonical("/tmp/codex-project-source/history")])
        XCTAssertNil(store.selectedProject)
        XCTAssertNil(store.preferences.selectedProject)
        XCTAssertEqual(store.navigation, .scope(.all))
        XCTAssertEqual(store.selectedSessionID, "history")
        let methods = await client.recordedMethods()
        XCTAssertEqual(methods, ["thread/list", "thread/list"])
        XCTAssertEqual(try Data(contentsOf: preferencesURL), legacy)
    }

    @MainActor
    func testFailedInitialLoadKeepsSavedProjectSelection() async {
        let client = ProjectHistoryClient(threads: [], fails: true)
        let store = makeStore(client)
        store.navigation = .project("/tmp/codex-project-source/saved")
        await store.refresh()
        XCTAssertEqual(store.selectedProject, "/tmp/codex-project-source/saved")
        XCTAssertNil(store.lastRefreshed)
        XCTAssertNotNil(store.errorMessage)
    }

    @MainActor
    func testSuccessfulEmptyHistoryClearsStaleProjectSelection() async {
        let store = makeStore(ProjectHistoryClient(threads: []))
        store.navigation = .project("/tmp/codex-project-source/manual")
        await store.refresh()
        XCTAssertEqual(store.navigation, .scope(.all))
        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertNil(store.selectedSessionID)
        store.newSession()
        XCTAssertTrue(store.errorMessage?.contains("先在终端使用 Codex") == true)
        XCTAssertFalse(store.isLaunching)
    }

    @MainActor
    func testRemovingProjectOnlyHidesSidebarEntryAndPersistsSelectionCleanup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ProjectRemovalTest-" + UUID().uuidString)
        let projectDirectory = directory.appendingPathComponent("kept-project", isDirectory: true)
        let otherProjectDirectory = directory.appendingPathComponent("other-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherProjectDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        let projectPath = ProjectPath.canonical(projectDirectory.path)
        let client = ProjectHistoryClient(threads: [
            thread("kept-session", cwd: projectPath),
            thread("other-session", cwd: ProjectPath.canonical(otherProjectDirectory.path)),
        ])
        let store = AppStore(repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)
        await store.refresh()
        store.preferences.favoriteSessions = ["kept-session"]
        store.toggleProjectFavorite(projectPath)
        store.navigate(.project(projectPath))

        store.removeProject(projectPath)

        XCTAssertFalse(store.projects.contains { $0.path == projectPath })
        XCTAssertNil(store.selectedProject)
        XCTAssertEqual(store.navigation, .scope(.all))
        XCTAssertNil(store.preferences.selectedProject)
        XCTAssertTrue(store.preferences.favoriteProjects.isEmpty)
        XCTAssertEqual(store.preferences.favoriteSessions, ["kept-session"])
        XCTAssertTrue(store.preferences.removedProjects.contains(projectPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectDirectory.path))
        XCTAssertTrue(store.visibleSessions.contains { $0.id == "kept-session" })

        let persisted = try PreferencesFile(url: preferencesURL).load()
        XCTAssertNil(persisted.selectedProject)
        XCTAssertEqual(persisted.scope, SessionScope.all.rawValue)
        XCTAssertTrue(persisted.favoriteProjects.isEmpty)
        XCTAssertEqual(persisted.favoriteSessions, ["kept-session"])
        XCTAssertTrue(persisted.removedProjects.contains(projectPath))

        let reopenedStore = AppStore(
            repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)
        await reopenedStore.refresh()
        XCTAssertFalse(reopenedStore.projects.contains { $0.path == projectPath })
        XCTAssertTrue(reopenedStore.visibleSessions.contains { $0.id == "kept-session" })
        await reopenedStore.shutdown()

        let methods = await client.recordedMethods()
        XCTAssertEqual(methods, Array(repeating: "thread/list", count: 4))

        store.restoreProject(projectPath, selecting: store.sessions.first { $0.id == "kept-session" })

        XCTAssertEqual(store.selectedProject, projectPath)
        XCTAssertEqual(store.selectedSessionID, "kept-session")
        XCTAssertFalse(store.preferences.removedProjects.contains(projectPath))
        XCTAssertTrue(store.projects.contains { $0.path == projectPath })
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectDirectory.path))
        await store.shutdown()
    }

    @MainActor
    func testRefreshRemovesProjectsThatNoLongerHaveCodexSessions() async {
        let projectPath = ProjectPath.canonical("/tmp/codex-project-source/disappeared")
        let client = ProjectRefreshHistoryClient(activeSnapshots: [[thread("disappeared", cwd: projectPath)], []])
        let store = AppStore(
            repository: SessionRepository(client: client),
            preferencesURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "ProjectRefreshTest-" + UUID().uuidString + ".json"),
            demo: false)

        await store.refresh()
        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        store.navigate(.project(projectPath))

        await store.refresh()

        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertNil(store.selectedProject)
        XCTAssertEqual(store.navigation, .scope(.all))
        let methods = await client.recordedMethods()
        XCTAssertEqual(methods, Array(repeating: "thread/list", count: 4))
        await store.shutdown()
    }

    @MainActor
    func testArchivedOnlyProjectShowsArchiveCountInsteadOfAppearingEmpty() async {
        let projectPath = ProjectPath.canonical("/tmp/codex-project-source/archived-only")
        let client = ProjectHistoryClient(threads: [], archivedThreads: [thread("archived-session", cwd: projectPath)])
        let store = AppStore(
            repository: SessionRepository(client: client),
            preferencesURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "ProjectArchiveTest-" + UUID().uuidString + ".json"),
            demo: false)

        await store.refresh()

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.projects.first?.sessionCount, 0)
        XCTAssertEqual(store.archivedSessionCount(in: projectPath), 1)
        store.navigate(.project(projectPath))
        store.showArchivedInProject = true
        XCTAssertEqual(store.visibleSessions.map(\.id), ["archived-session"])
        await store.shutdown()
    }

    @MainActor
    private func makeStore(_ client: ProjectHistoryClient) -> AppStore {
        AppStore(
            repository: SessionRepository(client: client),
            preferencesURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "ProjectSourceTest-" + UUID().uuidString + ".json"), demo: false)
    }

    private func thread(_ identifier: String, cwd: String = "/tmp/codex-project-source/history") -> JSONValue {
        .object([
            "id": .string(identifier), "cwd": .string(cwd),
            "createdAt": .number(1), "updatedAt": .number(2), "source": .string("cli"),
        ])
    }
}

private actor ProjectHistoryClient: AppServerRequesting {
    private let threads: [JSONValue]
    private let archivedThreads: [JSONValue]
    private let fails: Bool
    private var methods: [String] = []

    init(threads: [JSONValue], archivedThreads: [JSONValue] = [], fails: Bool = false) {
        self.threads = threads
        self.archivedThreads = archivedThreads
        self.fails = fails
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        methods.append(method)
        guard method == "thread/list", !fails else { throw AppServerFailure(message: "History unavailable") }
        let values = params["archived"] == .bool(true) ? archivedThreads : threads
        return .object(["data": .array(values), "nextCursor": .null])
    }

    func recordedMethods() -> [String] { methods }
}

private actor ProjectRefreshHistoryClient: AppServerRequesting {
    private var activeSnapshots: [[JSONValue]]
    private var activeSnapshotIndex = 0
    private var methods: [String] = []

    init(activeSnapshots: [[JSONValue]]) {
        self.activeSnapshots = activeSnapshots
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        methods.append(method)
        guard method == "thread/list" else { throw AppServerFailure(message: "Unexpected method: \(method)") }
        if params["archived"] == .bool(true) {
            return .object(["data": .array([]), "nextCursor": .null])
        }
        let index = min(activeSnapshotIndex, activeSnapshots.count - 1)
        activeSnapshotIndex += 1
        return .object(["data": .array(activeSnapshots[index]), "nextCursor": .null])
    }

    func recordedMethods() -> [String] { methods }
}
