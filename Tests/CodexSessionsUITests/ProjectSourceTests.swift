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
        let saved = try PreferencesFile(url: preferencesURL).load()
        XCTAssertEqual(saved.favoriteProjects, ["/tmp/codex-project-source/manual"])
        XCTAssertEqual(saved.knownProjects, [ProjectPath.canonical("/tmp/codex-project-source/history")])
        let encoded = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: preferencesURL))
        XCTAssertNil(encoded.object["addedProjects"])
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
        XCTAssertTrue(store.errorMessage?.contains("请先添加或选择项目") == true)
        XCTAssertFalse(store.isLaunching)
    }

    @MainActor
    func testAddingProjectCreatesEmptySidebarEntryAndPersistsAcrossEmptyHistoryRestart() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let projectDirectory = fixture.directory.appendingPathComponent("new-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        let projectPath = ProjectPath.canonical(projectDirectory.path)
        let client = ProjectHistoryClient(threads: [])
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL, demo: false)
        store.navigation = .scope(.archived)
        store.search = "previous search"
        store.selectedSessionID = "previous-session"

        store.addProject(projectDirectory.path)

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.projects.first?.sessionCount, 0)
        XCTAssertEqual(store.selectedProject, projectPath)
        XCTAssertNil(store.selectedSessionID)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.visibleSessions.isEmpty)
        XCTAssertTrue(store.search.isEmpty)
        XCTAssertFalse(store.showArchivedInProject)
        let addMethods = await client.recordedMethods()
        XCTAssertTrue(addMethods.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: projectDirectory.path).isEmpty)
        let persisted = try PreferencesFile(url: fixture.preferencesURL).load()
        XCTAssertEqual(persisted.knownProjects, [projectPath])
        XCTAssertEqual(persisted.selectedProject, projectPath)
        XCTAssertNil(persisted.selectedSessionID)

        await store.refresh()
        XCTAssertEqual(store.selectedProject, projectPath)
        XCTAssertEqual(store.projects.first?.sessionCount, 0)
        await store.shutdown()
        let reopenedStore = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL, demo: false)
        await reopenedStore.refresh()

        XCTAssertEqual(reopenedStore.projects.map(\.path), [projectPath])
        XCTAssertEqual(reopenedStore.projects.first?.sessionCount, 0)
        XCTAssertEqual(reopenedStore.selectedProject, projectPath)
        XCTAssertTrue(reopenedStore.sessions.isEmpty)
        XCTAssertTrue(reopenedStore.visibleSessions.isEmpty)
        let refreshMethods = await client.recordedMethods()
        XCTAssertEqual(refreshMethods, Array(repeating: "thread/list", count: 4))
        await reopenedStore.shutdown()
    }

    @MainActor
    func testAddingDuplicateProjectUsesCanonicalPathAndRestoresHiddenEntry() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let projectDirectory = fixture.directory.appendingPathComponent("project", isDirectory: true)
        let aliasURL = fixture.directory.appendingPathComponent("project-alias", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: projectDirectory)
        let projectPath = ProjectPath.canonical(projectDirectory.path)
        let store = fixture.store(MutationClient([]))

        store.addProject(projectDirectory.path)
        store.toggleProjectFavorite(projectPath)
        store.search = "previous search"
        store.showArchivedInProject = true
        store.addProject(aliasURL.path)

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.preferences.knownProjects, [projectPath])
        XCTAssertEqual(store.preferences.favoriteProjects, [projectPath])
        XCTAssertTrue(store.search.isEmpty)
        XCTAssertFalse(store.showArchivedInProject)
        store.removeProject(projectPath)
        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertTrue(store.preferences.removedProjects.contains(projectPath))
        store.addProject(aliasURL.path)

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.selectedProject, projectPath)
        XCTAssertFalse(store.isProjectRemoved(projectPath))
        XCTAssertTrue(store.preferences.favoriteProjects.isEmpty)
        XCTAssertEqual(store.preferences.knownProjects, [projectPath])
        let persisted = try PreferencesFile(url: fixture.preferencesURL).load()
        XCTAssertEqual(persisted.knownProjects, [projectPath])
        XCTAssertFalse(persisted.removedProjects.contains(projectPath))
        await store.shutdown()
    }

    @MainActor
    func testAddingHistoryProjectPreservesItsSessions() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let projectDirectory = fixture.directory.appendingPathComponent("existing-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        let projectPath = ProjectPath.canonical(projectDirectory.path)
        let client = ProjectHistoryClient(threads: [thread("existing-session", cwd: projectPath)])
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL, demo: false)
        await store.refresh()

        store.addProject(projectDirectory.path)

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.projects.first?.sessionCount, 1)
        XCTAssertEqual(store.visibleSessions.map(\.id), ["existing-session"])
        XCTAssertEqual(store.selectedSessionID, "existing-session")
        let methods = await client.recordedMethods()
        XCTAssertEqual(methods, ["thread/list", "thread/list"])
        await store.shutdown()
    }

    @MainActor
    func testAddingProjectRejectsMissingFoldersAndRegularFilesWithoutSaving() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let regularFile = fixture.directory.appendingPathComponent("file.txt")
        try Data("file".utf8).write(to: regularFile)
        let store = fixture.store(MutationClient([]))
        store.navigation = .scope(.archived)
        store.search = "unchanged"

        for invalidPath in ["", "  ", fixture.directory.appendingPathComponent("missing").path, regularFile.path] {
            store.addProject(invalidPath)

            XCTAssertTrue(store.projects.isEmpty)
            XCTAssertTrue(store.preferences.knownProjects.isEmpty)
            XCTAssertEqual(store.navigation, .scope(.archived))
            XCTAssertEqual(store.search, "unchanged")
            XCTAssertNotNil(store.errorMessage)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.preferencesURL.path))
            store.dismissAlert()
        }
        await store.shutdown()
    }

    @MainActor
    func testAddingProjectIsBlockedWhileLoadingOrDeleting() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let deleteStarted = expectation(description: "Delete waits before adding a project")
        let client = MutationClient(
            [.failure("thread/delete", AppServerFailure(code: -32600, message: "Synthetic rejection"))],
            suspendedCalls: [1], didSuspend: { _ in deleteStarted.fulfill() })
        let store = fixture.store(client)
        let target = mutationSession("target")
        store.sessions = [target]
        store.selectedSessionID = target.id
        store.isLoading = true

        XCTAssertFalse(store.canAddProject)
        store.addProject(fixture.directory.path)
        store.chooseProjectFolder()
        XCTAssertTrue(store.preferences.knownProjects.isEmpty)
        XCTAssertEqual(store.navigation, .scope(.all))
        XCTAssertNil(store.errorMessage)
        store.isLoading = false
        store.requestSessionDeletion(target)
        let confirmation = try XCTUnwrap(store.pendingSessionDeletion)
        let deletion = Task { await store.confirmSessionDeletion(confirmation) }
        await fulfillment(of: [deleteStarted], timeout: 2)
        let savedPreferences = try? Data(contentsOf: fixture.preferencesURL)

        XCTAssertTrue(store.isDeletionInteractionLocked)
        XCTAssertFalse(store.canAddProject)
        store.addProject(fixture.directory.path)
        store.chooseProjectFolder()

        XCTAssertFalse(store.preferences.knownProjects.contains(ProjectPath.canonical(fixture.directory.path)))
        XCTAssertEqual(store.navigation, .scope(.all))
        XCTAssertEqual(store.selectedSessionID, target.id)
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.toast)
        XCTAssertEqual(try? Data(contentsOf: fixture.preferencesURL), savedPreferences)
        await client.release(1)
        await deletion.value
        XCTAssertTrue(store.canAddProject)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
        await store.shutdown()
    }

    @MainActor
    func testAddingProjectInDemoDoesNotWritePreferences() async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let projectPath = ProjectPath.canonical(fixture.directory.path)
        let store = AppStore(preferencesURL: fixture.preferencesURL, demo: true)

        store.addProject(fixture.directory.path)

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.selectedProject, projectPath)
        XCTAssertEqual(store.projects.first?.sessionCount, 0)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.preferencesURL.path))
        await store.shutdown()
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
    func testRefreshRetainsKnownProjectWithoutCodexSessionsAcrossRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ProjectRefreshTest-" + UUID().uuidString)
        let projectDirectory = directory.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectPath = ProjectPath.canonical(projectDirectory.path)
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        let client = ProjectRefreshHistoryClient(activeSnapshots: [[thread("disappeared", cwd: projectPath)], []])
        let store = AppStore(
            repository: SessionRepository(client: client),
            preferencesURL: preferencesURL,
            demo: false)

        await store.refresh()
        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        store.navigate(.project(projectPath))

        await store.refresh()

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.projects.first?.sessionCount, 0)
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.preferences.knownProjects.contains(projectPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectDirectory.path))
        let persisted = try PreferencesFile(url: preferencesURL).load()
        XCTAssertTrue(persisted.knownProjects.contains(projectPath))

        let reopenedStore = AppStore(
            repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)
        await reopenedStore.refresh()
        XCTAssertTrue(reopenedStore.sessions.isEmpty)
        XCTAssertEqual(reopenedStore.projects.map(\.path), [projectPath])
        XCTAssertEqual(reopenedStore.projects.first?.sessionCount, 0)
        let methods = await client.recordedMethods()
        XCTAssertEqual(methods, Array(repeating: "thread/list", count: 6))
        await reopenedStore.shutdown()
        await store.shutdown()
    }

    @MainActor
    func testStartedThreadRetainsDiscoveredProjectAcrossEmptyHistoryRestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ProjectEventTest-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectPath = ProjectPath.canonical(directory.appendingPathComponent("project").path)
        let preferencesURL = directory.appendingPathComponent("preferences.json")
        let client = ProjectHistoryClient(threads: [])
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)

        store.receive(
            AppServerNotification(
                method: "thread/started", params: .object(["thread": thread("started", cwd: projectPath)])))

        XCTAssertEqual(store.projects.map(\.path), [projectPath])
        XCTAssertEqual(store.projects.first?.sessionCount, 1)
        let persisted = try PreferencesFile(url: preferencesURL).load()
        XCTAssertEqual(persisted.knownProjects, [projectPath])
        await store.shutdown()

        let reopenedStore = AppStore(
            repository: SessionRepository(client: client), preferencesURL: preferencesURL, demo: false)
        await reopenedStore.refresh()

        XCTAssertTrue(reopenedStore.sessions.isEmpty)
        XCTAssertEqual(reopenedStore.projects.map(\.path), [projectPath])
        XCTAssertEqual(reopenedStore.projects.first?.sessionCount, 0)
        await reopenedStore.shutdown()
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
