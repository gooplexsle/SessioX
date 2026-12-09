import Foundation

public enum SessionRuntimeStatus: Hashable, Sendable {
    case unknown, notLoaded, idle, active, waitingOnApproval, waitingOnUserInput, systemError

    public var label: String {
        switch self {
        case .unknown: return "未知"
        case .notLoaded: return "未载入当前服务"
        case .idle: return "空闲"
        case .active: return "正在执行"
        case .waitingOnApproval: return "等待审批"
        case .waitingOnUserInput: return "等待输入"
        case .systemError: return "服务错误"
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
        isArchived: Bool = false,
        isSubagent: Bool = false
    ) {
        self.id = id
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

    public var displayTitle: String { title.isEmpty ? "未命名会话" : title }
    public var projectName: String { URL(fileURLWithPath: projectPath).lastPathComponent }
    public var searchableText: String { [title, preview, projectPath, branch, id].joined(separator: "\n") }
}

public struct ProjectRecord: Identifiable, Hashable {
    public var id: String { path }
    public let path: String
    public let sessionCount: Int
    public let lastActivity: Date?
    public let isFavorite: Bool
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    public var exists: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

public enum MessageRole: String, Sendable {
    case user, assistant, tool
    public var label: String {
        switch self {
        case .user: return "你"
        case .assistant: return "Codex"
        case .tool: return "工具"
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
        case .all: return "全部会话"
        case .recent: return "最近七天"
        case .starred: return "收藏会话"
        case .archived: return "已归档"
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
        case .updated: return "最近更新"
        case .created: return "创建时间"
        case .title: return "会话标题"
        }
    }
}

public enum SessionQuery {
    public static func filter(
        _ sessions: [SessionRecord], project: String?, scope: SessionScope,
        search: String, favorites: Set<String>, showSubagents: Bool,
        sort: SessionSort = .updated, now: Date = Date()
    ) -> [SessionRecord] {
        let terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
        return sessions.filter { session in
            guard showSubagents || !session.isSubagent else { return false }
            guard project == nil || session.projectPath == project else { return false }
            switch scope {
            case .all: guard !session.isArchived else { return false }
            case .recent:
                guard !session.isArchived, session.updatedAt >= now.addingTimeInterval(-7 * 86400) else { return false }
            case .starred: guard favorites.contains(session.id) else { return false }
            case .archived: guard session.isArchived else { return false }
            }
            return terms.allSatisfy { session.searchableText.localizedStandardContains($0) }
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

    public static func projects(sessions: [SessionRecord], favorites: Set<String>, showSubagents: Bool)
        -> [ProjectRecord]
    {
        let visible = sessions.filter { showSubagents || !$0.isSubagent }
        let grouped = Dictionary(grouping: visible, by: \.projectPath)
        return grouped.map { path, records in
            return ProjectRecord(
                path: path, sessionCount: records.filter { !$0.isArchived }.count,
                lastActivity: records.map(\.updatedAt).max(), isFavorite: favorites.contains(path))
        }.sorted { left, right in
            if left.isFavorite != right.isFavorite { return left.isFavorite }
            if left.lastActivity != right.lastActivity {
                return (left.lastActivity ?? .distantPast) > (right.lastActivity ?? .distantPast)
            }
            return left.path.localizedStandardCompare(right.path) == .orderedAscending
        }
    }
}
