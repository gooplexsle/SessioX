import Foundation

public enum ProjectGitBranch: Equatable, Sendable {
    case branch(String)
    case detached(String)
}

public protocol ProjectGitBranchReading: Sendable {
    func branch(for projectPath: String, forceRefresh: Bool) async -> ProjectGitBranch?
}

public actor ProjectGitBranchReader: ProjectGitBranchReading {
    private struct CacheEntry {
        let result: ProjectGitBranch?
        let expiresAt: Date
    }

    private let cacheLifetime: TimeInterval
    private let now: @Sendable () -> Date
    private var cache: [String: CacheEntry] = [:]

    public init(cacheLifetime: TimeInterval = 10) {
        self.cacheLifetime = max(0, cacheLifetime)
        now = { Date() }
    }

    init(cacheLifetime: TimeInterval, now: @escaping @Sendable () -> Date) {
        self.cacheLifetime = max(0, cacheLifetime)
        self.now = now
    }

    public func branch(for projectPath: String, forceRefresh: Bool = false) async -> ProjectGitBranch? {
        let canonicalPath = ProjectPath.canonical(projectPath)
        let timestamp = now()

        if !forceRefresh, let cached = cache[canonicalPath], timestamp < cached.expiresAt {
            return cached.result
        }

        let result = Self.readBranch(startingAt: URL(fileURLWithPath: canonicalPath, isDirectory: true))
        cache[canonicalPath] = CacheEntry(result: result, expiresAt: timestamp.addingTimeInterval(cacheLifetime))
        return result
    }

    private static func readBranch(startingAt projectURL: URL) -> ProjectGitBranch? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: projectURL.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return nil }

        var directory = projectURL
        while true {
            let gitEntry = directory.appendingPathComponent(".git", isDirectory: false)
            if FileManager.default.fileExists(atPath: gitEntry.path) {
                guard let gitDirectory = resolveGitDirectory(from: gitEntry),
                    let head = try? String(contentsOf: gitDirectory.appendingPathComponent("HEAD"), encoding: .utf8)
                else { return nil }
                return parseHead(head)
            }

            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { return nil }
            directory = parent
        }
    }

    private static func resolveGitDirectory(from gitEntry: URL) -> URL? {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: gitEntry.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return gitEntry
        }

        guard let contents = try? String(contentsOf: gitEntry, encoding: .utf8) else { return nil }
        let marker = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "gitdir: "
        guard marker.hasPrefix(prefix) else { return nil }

        let path = String(marker.dropFirst(prefix.count))
        guard !path.isEmpty else { return nil }
        let gitDirectoryURL = URL(fileURLWithPath: path, relativeTo: gitEntry.deletingLastPathComponent())
            .standardizedFileURL
        var targetIsDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitDirectoryURL.path, isDirectory: &targetIsDirectory),
            targetIsDirectory.boolValue
        else { return nil }
        return gitDirectoryURL
    }

    private static func parseHead(_ contents: String) -> ProjectGitBranch? {
        let head = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("ref: ") {
            let reference = String(head.dropFirst("ref: ".count))
            let branchPrefix = "refs/heads/"
            guard reference.hasPrefix(branchPrefix) else { return nil }
            let name = String(reference.dropFirst(branchPrefix.count))
            guard !name.isEmpty else { return nil }
            return .branch(name)
        }

        guard head.count >= 7, head.allSatisfy(\.isHexDigit) else { return nil }
        return .detached(String(head.prefix(7)))
    }
}
