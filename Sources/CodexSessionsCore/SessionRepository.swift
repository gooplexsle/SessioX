import Foundation

public struct ThreadMetadata: Identifiable, Equatable, Sendable {
    public let id: String
    public let projectPath: String
    public let title: String
    public let createdAt: Date
    public let updatedAt: Date
    public let isArchived: Bool?

    public init(
        id: String, projectPath: String, title: String, createdAt: Date, updatedAt: Date, isArchived: Bool? = nil
    ) {
        self.id = id
        self.projectPath = ProjectPath.canonical(projectPath)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isArchived = isArchived
    }

    public init(session: SessionRecord) {
        self.init(
            id: session.id, projectPath: session.projectPath, title: session.title,
            createdAt: session.createdAt, updatedAt: session.updatedAt, isArchived: session.isArchived)
    }

    public var displayTitle: String { title.isEmpty ? L10n.string("未命名会话") : title }
}

public actor SessionRepository {
    private let client: any AppServerRequesting

    public init(client: any AppServerRequesting) { self.client = client }

    public func readThreadMetadata(id: String) async throws -> ThreadMetadata {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppServerFailure(message: L10n.string("缺少要查看的会话 ID。"))
        }
        try Task.checkCancellation()
        let result = try await client.request(
            method: "thread/read",
            params: .object([
                "threadId": .string(id), "includeTurns": .bool(false),
            ]))
        try Task.checkCancellation()
        guard case .object = result, case .object = result["thread"] else {
            throw AppServerFailure(message: L10n.string("Codex thread/read 响应格式不受支持，无法读取会话信息。"))
        }
        let thread = result["thread"]
        guard let identifier = thread["id"].string, !identifier.isEmpty,
            let projectPath = thread["cwd"].string, projectPath.hasPrefix("/"),
            let createdAt = thread["createdAt"].number, createdAt.isFinite,
            let updatedAt = thread["updatedAt"].number, updatedAt.isFinite
        else {
            throw AppServerFailure(message: L10n.string("Codex API 返回的会话缺少必要字段，请检查 CLI 版本。"))
        }
        guard identifier == id else {
            throw AppServerFailure(
                message: L10n.string("Codex thread/read 返回的会话 ID 与请求不一致，无法读取会话信息。"))
        }
        let name = thread["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = name.isEmpty ? String((thread["preview"].string ?? "").prefix(100)) : name
        return ThreadMetadata(
            id: identifier, projectPath: projectPath, title: title,
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt), isArchived: thread["archived"].bool)
    }

    public func archiveSession(id: String) async throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppServerFailure(message: L10n.string("缺少要归档的会话 ID。"))
        }
        try Task.checkCancellation()
        let result = try await client.request(method: "thread/archive", params: .object(["threadId": .string(id)]))
        guard case .object = result else {
            throw AppServerFailure(
                message: L10n.string("Codex thread/archive 响应格式不受支持，无法确认归档结果，请刷新会话列表。"))
        }
    }

    public func unarchiveSession(id: String) async throws -> SessionRecord {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppServerFailure(message: L10n.string("缺少要取消归档的会话 ID。"))
        }
        try Task.checkCancellation()
        let result = try await client.request(method: "thread/unarchive", params: .object(["threadId": .string(id)]))
        guard case .object = result, case .object = result["thread"] else {
            throw AppServerFailure(
                message: L10n.string("Codex thread/unarchive 响应格式不受支持，无法确认取消归档结果，请刷新会话列表。"))
        }
        let session = try CodexAPIMapper.thread(result["thread"], archived: false)
        guard session.id == id else {
            throw AppServerFailure(
                message: L10n.string("Codex thread/unarchive 返回的会话 ID 与请求不一致，无法确认取消归档结果，请刷新会话列表。"))
        }
        return session
    }

    public func deleteSession(id: String) async throws {
        guard !id.isEmpty else {
            throw AppServerFailure(message: L10n.string("缺少要删除的会话 ID。"))
        }
        try Task.checkCancellation()
        let result = try await client.request(method: "thread/delete", params: .object(["threadId": .string(id)]))
        guard case .object = result else {
            throw AppServerFailure(
                message: L10n.string("Codex thread/delete 响应格式不受支持，无法确认删除结果，请刷新会话列表。"))
        }
    }

    public func loadSessions(showSubagents: Bool = false) async throws -> SessionSnapshot {
        var records: [String: SessionRecord] = [:]
        for archived in [false, true] {
            var cursor: String?
            var seenCursors: Set<String> = []
            repeat {
                var params: [String: JSONValue] = [
                    "limit": .number(100), "archived": .bool(archived), "sortKey": .string("updated_at"),
                    "modelProviders": .array([]),
                ]
                if let cursor { params["cursor"] = .string(cursor) }
                if showSubagents {
                    params["sourceKinds"] = .array(
                        [
                            "cli", "vscode", "exec", "appServer", "subAgent", "subAgentReview",
                            "subAgentCompact", "subAgentThreadSpawn", "subAgentOther", "unknown",
                        ].map(JSONValue.string))
                }
                let result = try await client.request(method: "thread/list", params: .object(params))
                guard case .array(let data) = result["data"] else {
                    throw AppServerFailure(message: L10n.string("Codex thread/list 响应格式不受支持。"))
                }
                for value in data {
                    let record = try CodexAPIMapper.thread(value, archived: archived)
                    records[record.id] = record
                }
                cursor = result["nextCursor"].string
                if let cursor, !seenCursors.insert(cursor).inserted {
                    throw AppServerFailure(message: L10n.string("Codex 返回了重复的会话分页游标，请手动重试。"))
                }
            } while cursor != nil
        }
        return SessionSnapshot(
            sessions: records.values.sorted { $0.updatedAt > $1.updatedAt }, source: "Codex App Server API")
    }

    public func loadTranscriptPage(for session: SessionRecord, includeTools: Bool = false, cursor: String? = nil)
        async throws -> TranscriptPage
    {
        guard session.historyMode == "paginated" else {
            throw AppServerFailure(message: L10n.string("当前 Codex 历史格式不支持单页读取：%@。", session.historyMode))
        }
        let page = try await fetchTranscriptPage(for: session.id, includeTools: includeTools, cursor: cursor)
        return TranscriptPage(messages: page.messages.reversed(), nextCursor: page.nextCursor)
    }

    private func fetchTranscriptPage(for sessionID: String, includeTools: Bool, cursor: String?) async throws
        -> (messages: [SessionMessage], nextCursor: String?)
    {
        try Task.checkCancellation()
        var params: [String: JSONValue] = [
            "threadId": .string(sessionID), "limit": .number(100), "sortDirection": .string("desc"),
        ]
        if let cursor { params["cursor"] = .string(cursor) }
        let result = try await client.request(method: "thread/items/list", params: .object(params))
        try Task.checkCancellation()
        guard case .array(let entries) = result["data"] else {
            throw AppServerFailure(message: L10n.string("Codex thread/items/list 响应格式不受支持。"))
        }
        let nextCursor: String?
        switch result["nextCursor"] {
        case .null: nextCursor = nil
        case .string(let value): nextCursor = value
        default: throw AppServerFailure(message: L10n.string("Codex thread/items/list 分页游标格式不受支持。"))
        }
        if let nextCursor, nextCursor == cursor {
            throw AppServerFailure(message: L10n.string("Codex 返回了重复的消息分页游标，请手动重试。"))
        }
        var messages: [SessionMessage] = []
        var seenIDs: Set<String> = []
        for entry in entries {
            let timestamp = (entry["startedAtMs"].number ?? entry["completedAtMs"].number).map {
                Date(timeIntervalSince1970: $0 / 1000)
            }
            if let message = CodexAPIMapper.message(entry["item"], timestamp: timestamp, includeTools: includeTools),
                seenIDs.insert(message.id).inserted
            {
                messages.append(message)
            }
        }
        return (messages, nextCursor)
    }

    public func loadTranscript(for session: SessionRecord, includeTools: Bool = false, limit: Int = 200) async throws
        -> Transcript
    {
        let boundedLimit = min(max(limit, 1), 10_000)
        if session.historyMode == "legacy" {
            let result = try await client.request(
                method: "thread/read",
                params: .object([
                    "threadId": .string(session.id), "includeTurns": .bool(true),
                ]))
            guard case .array(let turns) = result["thread"]["turns"] else {
                throw AppServerFailure(message: L10n.string("Codex thread/read 响应格式不受支持。"))
            }
            let messages = turns.flatMap { turn in
                turn["items"].array.compactMap { item in
                    CodexAPIMapper.message(
                        item, timestamp: turn["startedAt"].number.map(Date.init(timeIntervalSince1970:)),
                        includeTools: includeTools)
                }
            }
            return Transcript(
                messages: Array(messages.suffix(boundedLimit)), hasEarlierMessages: messages.count > boundedLimit)
        }
        guard session.historyMode == "paginated" else {
            throw AppServerFailure(
                message: L10n.string("当前 Codex 历史格式尚未受支持：%@。请更新应用后再读取。", session.historyMode))
        }
        var messages: [SessionMessage] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        var seenIDs: Set<String> = []
        var pages = 0
        repeat {
            let page = try await fetchTranscriptPage(for: session.id, includeTools: includeTools, cursor: cursor)
            for message in page.messages where seenIDs.insert(message.id).inserted {
                messages.append(message)
            }
            cursor = page.nextCursor
            if let cursor, !seenCursors.insert(cursor).inserted {
                throw AppServerFailure(message: L10n.string("Codex 返回了重复的消息分页游标，请手动重试。"))
            }
            pages += 1
        } while cursor != nil && messages.count < boundedLimit && pages < 200
        var warnings: [String] = []
        if pages >= 200 && cursor != nil {
            warnings.append(L10n.string("当前已读取 20,000 项历史记录。更早的内容请在 Codex 中查看。"))
        }
        return Transcript(
            messages: Array(messages.prefix(boundedLimit).reversed()),
            hasEarlierMessages: cursor != nil || messages.count > boundedLimit, warnings: warnings)
    }
}
