import Foundation

public enum SessionRuntimeStatus: Hashable, Sendable {
    case unknown, notLoaded, idle, active, waitingOnApproval, waitingOnUserInput, systemError

    public var label: String {
        switch self {
        case .unknown: return L10n.string("未知")
        case .notLoaded: return L10n.string("未载入当前服务")
        case .idle: return L10n.string("空闲")
        case .active: return L10n.string("正在执行")
        case .waitingOnApproval: return L10n.string("等待审批")
        case .waitingOnUserInput: return L10n.string("等待输入")
        case .systemError: return L10n.string("服务错误")
        }
    }
}

public enum ProjectPath {
    public static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            .standardizedFileURL.resolvingSymlinksInPath().path
    }

    public static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

public struct SessionRecord: Identifiable, Hashable, Sendable {
    public let id: String
    public var agentID: AgentID
    public var projectPath: String
    public var title: String
    public var preview: String
    public var createdAt: Date
    public var updatedAt: Date
    public var model: String
    public var branch: String
    public var source: String
    public var runtimeStatus: SessionRuntimeStatus
    public var historyMode: String
    public var isArchived: Bool
    public var isSubagent: Bool

    public init(
        id: String, projectPath: String, title: String, preview: String = "",
        createdAt: Date, updatedAt: Date, model: String = "", branch: String = "",
        source: String = "", runtimeStatus: SessionRuntimeStatus = .unknown, historyMode: String = "legacy",
        isArchived: Bool = false, agentID: AgentID = .codex,
        isSubagent: Bool = false
    ) {
        self.id = id
        self.agentID = agentID
        self.projectPath = ProjectPath.canonical(projectPath)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preview = preview
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.model = model
        self.branch = branch
        self.source = source
        self.runtimeStatus = runtimeStatus
        self.historyMode = historyMode
        self.isArchived = isArchived
        self.isSubagent = isSubagent
    }

    public var displayTitle: String { title.isEmpty ? L10n.string("未命名会话") : title }
    public var projectName: String { URL(fileURLWithPath: projectPath).lastPathComponent }
    public var searchableText: String { [title, preview, projectPath, branch, id].joined(separator: "\n") }
}

public struct ProjectRecord: Identifiable, Hashable {
    public var id: String { path }
    public let path: String
    public let sessionCount: Int
    public let archivedSessionCount: Int
    public let lastActivity: Date?
    public let isFavorite: Bool
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    public var exists: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

public enum MessageRole: String, Hashable, Sendable {
    case user, assistant, tool
    public var label: String {
        switch self {
        case .user: return L10n.string("你")
        case .assistant: return L10n.string("Codex")
        case .tool: return L10n.string("工具")
        }
    }
}

public struct SessionMessage: Identifiable, Sendable {
    public let id: String
    public let role: MessageRole
    public let text: String
    public let timestamp: Date?
    public let kind: String

    public init(id: String, role: MessageRole, text: String, timestamp: Date? = nil, kind: String = "") {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.kind = kind
    }
}

public struct SessionSnapshot: Sendable {
    public var sessions: [SessionRecord]
    public var warnings: [String]
    public var source: String
    public init(sessions: [SessionRecord], warnings: [String] = [], source: String) {
        self.sessions = sessions
        self.warnings = warnings
        self.source = source
    }
}

public struct Transcript: Sendable {
    public var messages: [SessionMessage]
    public var hasEarlierMessages: Bool
    public var warnings: [String]
    public init(messages: [SessionMessage], hasEarlierMessages: Bool = false, warnings: [String] = []) {
        self.messages = messages
        self.hasEarlierMessages = hasEarlierMessages
        self.warnings = warnings
    }
}

public struct TranscriptPage: Sendable {
    public var messages: [SessionMessage]
    public var nextCursor: String?
    public var warnings: [String]

    public init(messages: [SessionMessage], nextCursor: String? = nil, warnings: [String] = []) {
        self.messages = messages
        self.nextCursor = nextCursor
        self.warnings = warnings
    }
}

public enum SessionScope: String, CaseIterable, Identifiable {
    case all, recent, starred, archived
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: return L10n.string("全部会话")
        case .recent: return L10n.string("最近七天")
        case .starred: return L10n.string("收藏会话")
        case .archived: return L10n.string("已归档")
        }
    }
    public var symbol: String {
        switch self {
        case .all: return "bubble.left.and.bubble.right"
        case .recent: return "clock"
        case .starred: return "star"
        case .archived: return "archivebox"
        }
    }
}

public enum SessionSort: String, CaseIterable, Identifiable {
    case updated, created, title
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .updated: return L10n.string("最近更新")
        case .created: return L10n.string("创建时间")
        case .title: return L10n.string("会话标题")
        }
    }
}

public enum SessionQuery {
    private static func matches(
        _ session: SessionRecord, project: String?, scope: SessionScope,
        terms: [String], favorites: Set<String>, showSubagents: Bool, now: Date
    ) -> Bool {
        guard showSubagents || !session.isSubagent else { return false }
        guard project == nil || session.projectPath == project else { return false }
        switch scope {
        case .all:
            guard !session.isArchived else { return false }
        case .recent:
            guard !session.isArchived, session.updatedAt >= now.addingTimeInterval(-7 * 86400) else { return false }
        case .starred:
            guard favorites.contains(session.id) else { return false }
        case .archived:
            guard session.isArchived else { return false }
        }
        return terms.allSatisfy { term in
            session.title.localizedStandardContains(term)
                || session.preview.localizedStandardContains(term)
                || session.projectPath.localizedStandardContains(term)
                || session.branch.localizedStandardContains(term)
                || session.id.localizedStandardContains(term)
        }
    }

    /// Counts sessions matching the same predicates as `filter` without sorting
    /// the result. This is used by sidebar scope badges where ordering is not
    /// needed and avoids an otherwise unnecessary O(N log N) sort.
    public static func count(
        _ sessions: [SessionRecord], project: String?, scope: SessionScope,
        search: String, favorites: Set<String>, showSubagents: Bool,
        now: Date = Date()
    ) -> Int {
        let terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return sessions.reduce(into: 0) { count, session in
            if matches(
                session, project: project, scope: scope, terms: terms, favorites: favorites,
                showSubagents: showSubagents, now: now)
            {
                count += 1
            }
        }
    }

    public static func filter(
        _ sessions: [SessionRecord], project: String?, scope: SessionScope,
        search: String, favorites: Set<String>, showSubagents: Bool,
        sort: SessionSort = .updated, now: Date = Date()
    ) -> [SessionRecord] {
        let terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return sessions.filter { session in
            matches(
                session, project: project, scope: scope, terms: terms, favorites: favorites,
                showSubagents: showSubagents, now: now)
        }.sorted { left, right in
            switch sort {
            case .updated:
                return left.updatedAt == right.updatedAt ? left.id < right.id : left.updatedAt > right.updatedAt
            case .created:
                return left.createdAt == right.createdAt ? left.id < right.id : left.createdAt > right.createdAt
            case .title:
                let comparison = left.displayTitle.localizedStandardCompare(right.displayTitle)
                return comparison == .orderedSame ? left.id < right.id : comparison == .orderedAscending
            }
        }
    }

    public static func projects(
        sessions: [SessionRecord], favorites: Set<String>, showSubagents: Bool,
        knownProjects: Set<String> = []
    ) -> [ProjectRecord] {
        struct Aggregate {
            var activeSessionCount = 0
            var archivedSessionCount = 0
            var lastActivity: Date?
        }

        var aggregates: [String: Aggregate] = [:]
        for session in sessions where showSubagents || !session.isSubagent {
            var aggregate = aggregates[session.projectPath, default: Aggregate()]
            if !session.isArchived {
                aggregate.activeSessionCount += 1
            } else {
                aggregate.archivedSessionCount += 1
            }
            if aggregate.lastActivity.map({ session.updatedAt > $0 }) ?? true {
                aggregate.lastActivity = session.updatedAt
            }
            aggregates[session.projectPath] = aggregate
        }
        for path in knownProjects {
            let key = ProjectPath.canonical(path)
            if aggregates[key] == nil {
                aggregates[key] = Aggregate()
            }
        }

        return aggregates.map { path, aggregate in
            ProjectRecord(
                path: path, sessionCount: aggregate.activeSessionCount,
                archivedSessionCount: aggregate.archivedSessionCount,
                lastActivity: aggregate.lastActivity, isFavorite: favorites.contains(path))
        }.sorted { left, right in
            if left.isFavorite != right.isFavorite { return left.isFavorite }
            if left.lastActivity != right.lastActivity {
                return (left.lastActivity ?? .distantPast) > (right.lastActivity ?? .distantPast)
            }
            return left.path.localizedStandardCompare(right.path) == .orderedAscending
        }
    }
}
