import Foundation
import XCTest

@testable import CodexSessionsCore

final class ProjectGitBranchReaderTests: XCTestCase {
    func testReadsBranchFromRepositoryAndNestedProjectDirectory() async throws {
        let fixture = try GitFixture(name: "仓库 with spaces")
        defer { fixture.remove() }
        try fixture.makeGitDirectory(head: "ref: refs/heads/feature/项目搜索\n")
        let nestedProject = fixture.root.appendingPathComponent("Sources/Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedProject, withIntermediateDirectories: true)

        let branch = await ProjectGitBranchReader().branch(for: nestedProject.path)

        XCTAssertEqual(branch, .branch("feature/项目搜索"))
    }

    func testReadsRelativeGitDirectoryPointerForWorktree() async throws {
        let fixture = try GitFixture(name: "main repo")
        defer { fixture.remove() }
        let commonGitDirectory = fixture.root.appendingPathComponent(".git", isDirectory: true)
        let worktreeGitDirectory = commonGitDirectory.appendingPathComponent("worktrees/feature", isDirectory: true)
        try FileManager.default.createDirectory(at: worktreeGitDirectory, withIntermediateDirectories: true)
        try write("ref: refs/heads/feature/worktree\n", to: commonGitDirectory.appendingPathComponent("HEAD"))
        try write("ref: refs/heads/feature/worktree\n", to: worktreeGitDirectory.appendingPathComponent("HEAD"))

        let worktree = fixture.parent.appendingPathComponent("工作目录 with spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try write("gitdir: ../main repo/.git/worktrees/feature\n", to: worktree.appendingPathComponent(".git"))

        let branch = await ProjectGitBranchReader().branch(for: worktree.path)

        XCTAssertEqual(branch, .branch("feature/worktree"))
    }

    func testReadsAbsoluteGitDirectoryPointerForSubmodule() async throws {
        let fixture = try GitFixture(name: "submodule host")
        defer { fixture.remove() }
        let submodule = fixture.root.appendingPathComponent("Modules/子模块", isDirectory: true)
        try FileManager.default.createDirectory(at: submodule, withIntermediateDirectories: true)
        let submoduleGitDirectory = fixture.root.appendingPathComponent(".git/modules/submodule", isDirectory: true)
        try FileManager.default.createDirectory(at: submoduleGitDirectory, withIntermediateDirectories: true)
        try write("ref: refs/heads/submodule-branch\n", to: submoduleGitDirectory.appendingPathComponent("HEAD"))
        try write("gitdir: \(submoduleGitDirectory.path)\n", to: submodule.appendingPathComponent(".git"))

        let branch = await ProjectGitBranchReader().branch(for: submodule.path)

        XCTAssertEqual(branch, .branch("submodule-branch"))
    }

    func testReadsDetachedHeadAndUnbornBranch() async throws {
        let fixture = try GitFixture(name: "detached repo")
        defer { fixture.remove() }
        try fixture.makeGitDirectory(head: "0123456789abcdef0123456789abcdef01234567\n")
        let detached = await ProjectGitBranchReader().branch(for: fixture.root.path)
        XCTAssertEqual(detached, .detached("0123456"))

        try write("ref: refs/heads/first-commit\n", to: fixture.root.appendingPathComponent(".git/HEAD"))
        let unborn = await ProjectGitBranchReader().branch(for: fixture.root.path, forceRefresh: true)
        XCTAssertEqual(unborn, .branch("first-commit"))
    }

    func testNonRepositoryAndMissingProjectHaveNoBranch() async throws {
        let fixture = try GitFixture(name: "ordinary folder")
        defer { fixture.remove() }
        let reader = ProjectGitBranchReader()

        let nonRepositoryBranch = await reader.branch(for: fixture.root.path)
        let missingPathBranch = await reader.branch(for: fixture.parent.appendingPathComponent("missing").path)
        XCTAssertNil(nonRepositoryBranch)
        XCTAssertNil(missingPathBranch)
    }

    func testCachesResultsAndSupportsForcedAndExpiredRefreshes() async throws {
        let fixture = try GitFixture(name: "cache repo")
        defer { fixture.remove() }
        try fixture.makeGitDirectory(head: "ref: refs/heads/first\n")
        let clock = MutableClock()
        let reader = ProjectGitBranchReader(cacheLifetime: 10, now: { clock.read() })

        let initial = await reader.branch(for: fixture.root.path)
        XCTAssertEqual(initial, .branch("first"))
        try write("ref: refs/heads/second\n", to: fixture.root.appendingPathComponent(".git/HEAD"))
        let cached = await reader.branch(for: fixture.root.path)
        let forced = await reader.branch(for: fixture.root.path, forceRefresh: true)
        XCTAssertEqual(cached, .branch("first"))
        XCTAssertEqual(forced, .branch("second"))

        try write("ref: refs/heads/third\n", to: fixture.root.appendingPathComponent(".git/HEAD"))
        clock.advance(by: 11)
        let expired = await reader.branch(for: fixture.root.path)
        XCTAssertEqual(expired, .branch("third"))
    }

    func testNegativeResultIsCachedAndForceRefreshFindsNewRepository() async throws {
        let fixture = try GitFixture(name: "negative cache")
        defer { fixture.remove() }
        let reader = ProjectGitBranchReader()

        let initial = await reader.branch(for: fixture.root.path)
        XCTAssertNil(initial)
        try fixture.makeGitDirectory(head: "ref: refs/heads/created\n")
        let cached = await reader.branch(for: fixture.root.path)
        let refreshed = await reader.branch(for: fixture.root.path, forceRefresh: true)
        XCTAssertNil(cached)
        XCTAssertEqual(refreshed, .branch("created"))
    }

    private func write(_ value: String, to url: URL) throws {
        try Data(value.utf8).write(to: url)
    }
}

private struct GitFixture {
    let parent: URL
    let root: URL

    init(name: String) throws {
        parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        root = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func makeGitDirectory(head: String) throws {
        let gitDirectory = root.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: gitDirectory, withIntermediateDirectories: true)
        try Data(head.utf8).write(to: gitDirectory.appendingPathComponent("HEAD"))
    }

    func remove() {
        try? FileManager.default.removeItem(at: parent)
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 0)

    func read() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        date.addTimeInterval(interval)
        lock.unlock()
    }
}
