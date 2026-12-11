import CodexSessionsCore
import XCTest

@testable import CodexSessions

final class ProjectSidebarStateTests: XCTestCase {
    func testProjectSearchFiltersNamesAndFullPathsWithoutCaseOrAccentSensitivity() {
        let paths = [
            "/tmp/sidebar-search/Café Console",
            "/tmp/sidebar-search/Équipe/工具箱",
            "/tmp/sidebar-search/苏珊/研究项目",
        ]
        let projects = SessionQuery.projects(
            sessions: [], favorites: [], showSubagents: false, knownProjects: Set(paths))

        XCTAssertEqual(ProjectSearch.filter(projects, query: "  CAFE  ").map(\.path), [paths[0]])
        XCTAssertEqual(ProjectSearch.filter(projects, query: "/equipe/工具").map(\.path), [paths[1]])
        XCTAssertEqual(ProjectSearch.filter(projects, query: "苏珊").map(\.path), [paths[2]])
        XCTAssertEqual(ProjectSearch.filter(projects, query: "e\u{301}QUIPE").map(\.path), [paths[1]])
        XCTAssertEqual(ProjectSearch.filter(projects, query: " \n "), projects)
        XCTAssertTrue(ProjectSearch.filter(projects, query: "does-not-exist").isEmpty)
        XCTAssertFalse(ProjectSearch.hasQuery(" \n "))
        XCTAssertTrue(ProjectSearch.hasQuery("alpha"))
    }

    func testProjectSearchPreservesFavoritesAndOrdinaryProjectOrderingAndCounts() {
        let paths = [
            "/tmp/sidebar-search/Café One", "/tmp/sidebar-search/Café Two",
            "/tmp/sidebar-search/Café Three", "/tmp/sidebar-search/Other",
        ]
        let sessions = paths.enumerated().map { index, path in
            SessionRecord(
                id: "search-\(index)", projectPath: path, title: "Synthetic search session", preview: "",
                createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: Double(index + 1)))
        }
        let projects = SessionQuery.projects(
            sessions: sessions, favorites: Set(paths.prefix(2)), showSubagents: false)
        let result = ProjectSearch.filter(projects, query: "CAFE")

        XCTAssertEqual(result.filter(\.isFavorite).map(\.path), [paths[1], paths[0]])
        XCTAssertEqual(result.filter { !$0.isFavorite }.map(\.path), [paths[2]])
        XCTAssertEqual(result.map(\.sessionCount), [1, 1, 1])
        XCTAssertEqual(projects.count, paths.count)
        XCTAssertEqual(ProjectSearch.filter(projects, query: ""), projects)
    }

    @MainActor
    func testBranchStorePublishesBranchDetachedAndUnavailableStates() async {
        let reader = SequenceBranchReader([.branch("feature/search"), .detached("a1b2c3d"), nil])
        let store = ProjectGitBranchStore(reader: reader)

        await store.refresh(path: "/tmp/sidebar-branch")
        XCTAssertEqual(store.state(for: "/tmp/sidebar-branch"), .branch("feature/search"))

        await store.refresh(path: "/tmp/sidebar-detached")
        XCTAssertEqual(store.state(for: "/tmp/sidebar-detached"), .detached("a1b2c3d"))

        await store.refresh(path: "/tmp/sidebar-not-git")
        XCTAssertEqual(store.state(for: "/tmp/sidebar-not-git"), .unavailable)
    }

    @MainActor
    func testLateBranchRefreshCannotReplaceNewerResultForSamePath() async {
        let reader = ControlledBranchReader()
        let store = ProjectGitBranchStore(reader: reader)
        let path = "/tmp/sidebar-refresh-race"

        let olderRequest = Task { await store.refresh(path: path, forceRefresh: true) }
        await reader.waitForCallCount(1)
        let newerRequest = Task { await store.refresh(path: path, forceRefresh: true) }
        await reader.waitForCallCount(2)

        await reader.resolve(callIndex: 1, result: .branch("newer"))
        await newerRequest.value
        XCTAssertEqual(store.state(for: path), .branch("newer"))

        await reader.resolve(callIndex: 0, result: .branch("older"))
        await olderRequest.value
        XCTAssertEqual(store.state(for: path), .branch("newer"))
    }
}

private actor SequenceBranchReader: ProjectGitBranchReading {
    private var results: [ProjectGitBranch?]

    init(_ results: [ProjectGitBranch?]) {
        self.results = results
    }

    func branch(for projectPath: String, forceRefresh: Bool) async -> ProjectGitBranch? {
        guard !results.isEmpty else { return nil }
        return results.removeFirst()
    }
}

private actor ControlledBranchReader: ProjectGitBranchReading {
    private var callCount = 0
    private var resultContinuations: [Int: CheckedContinuation<ProjectGitBranch?, Never>] = [:]
    private var callCountWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    func branch(for projectPath: String, forceRefresh: Bool) async -> ProjectGitBranch? {
        let callIndex = callCount
        callCount += 1
        notifyCallCountWaiters()
        return await withCheckedContinuation { continuation in
            resultContinuations[callIndex] = continuation
        }
    }

    func waitForCallCount(_ target: Int) async {
        guard callCount < target else { return }
        await withCheckedContinuation { continuation in
            callCountWaiters[target, default: []].append(continuation)
        }
    }

    func resolve(callIndex: Int, result: ProjectGitBranch?) {
        resultContinuations.removeValue(forKey: callIndex)?.resume(returning: result)
    }

    private func notifyCallCountWaiters() {
        let readyTargets = callCountWaiters.keys.filter { $0 <= callCount }
        for target in readyTargets {
            for continuation in callCountWaiters.removeValue(forKey: target) ?? [] {
                continuation.resume()
            }
        }
    }
}
