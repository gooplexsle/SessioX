import Foundation
import SQLite3

/// Reads OpenCode's local SQLite database and stores archive state separately.
/// Legacy-only sessions absent from the current CLI database can be deleted
/// locally; sessions present in session_v2 use the official CLI.
public actor OpenCodeSessionProvider: AgentSessionProvider {
    nonisolated public let databaseURL: URL
    nonisolated public let archiveMetadataURL: URL
    private let deleteRunner: @Sendable (AgentResumeCommand) async throws -> Void
    private var successfullyDeletedIdentities: Set<ArchiveIdentity> = []
    private var pendingLegacyCleanups: [ArchiveIdentity: Set<ArchiveIdentity>] = [:]

    public init(
        databaseURL: URL? = nil,
        archiveMetadataURL: URL? = nil,
        deleteRunner: (@Sendable (AgentResumeCommand) async throws -> Void)? = nil
    ) {
        self.databaseURL = Self.standardized(databaseURL ?? Self.defaultDatabaseURL())
        self.archiveMetadataURL = Self.standardized(archiveMetadataURL ?? Self.defaultArchiveMetadataURL())
        self.deleteRunner = deleteRunner ?? { command in try await Self.runProcess(command) }
    }

    nonisolated public var descriptor: AgentDescriptor {
        AgentDescriptor(
            id: .openCode,
            displayName: AgentID.openCode.displayName,
            symbol: "curlybraces",
            capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete, .toolMessages])
    }

    public func loadSessions(showSubagents: Bool = false) async throws -> SessionSnapshot {
        try Task.checkCancellation()
        let overrides = try readArchiveMetadata()
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return SessionSnapshot(sessions: [], source: "OpenCode local database")
        }

        do {
            let rows = try allSessionRows()
            let hasTables = try hasSessionTables()
            guard !rows.isEmpty || hasTables else {
                return SessionSnapshot(
                    sessions: [], warnings: ["OpenCode 数据库中没有可识别的会话表。"],
                    source: "OpenCode local database")
            }

            var preferredRows: [String: OpenCodeSessionRow] = [:]
            // Session v2 is deliberately visited first. A matching legacy row
            // never replaces it, while sessions that exist only in the older
            // schema remain visible.
            for row in rows where preferredRows[row.id] == nil {
                preferredRows[row.id] = row
            }

            let sessions = preferredRows.values.compactMap { row -> SessionRecord? in
                guard showSubagents || row.parentID == nil else { return nil }
                return makeSession(row, overrides: overrides)
            }.sorted { left, right in
                left.updatedAt == right.updatedAt ? left.id < right.id : left.updatedAt > right.updatedAt
            }
            return SessionSnapshot(sessions: sessions, source: "OpenCode local database")
        } catch let failure as AgentSessionFailure {
            throw failure
        } catch {
            throw AgentSessionFailure(message: "无法读取 OpenCode 会话数据库：\(error.localizedDescription)")
        }
    }

    public func loadTranscript(
        for session: SessionRecord, includeTools: Bool = false, limit: Int = 200
    ) async throws -> Transcript {
        try Task.checkCancellation()
        let sessionRow = try validatedSessionRow(for: session)
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            throw AgentSessionFailure(message: "找不到 OpenCode 本机会话数据库。")
        }

        do {
            let db = try SQLiteDatabase(url: databaseURL)
            let rows = try loadMessageRows(sessionID: sessionRow.id, database: db)
            let parts = try loadPartRows(sessionID: sessionRow.id, database: db)
            let messages = rows.sorted(by: Self.messageOrder).flatMap { row in
                Self.transcriptMessages(from: row, parts: parts[row.id] ?? [], includeTools: includeTools)
            }
            let boundedLimit = max(0, limit)
            let hasEarlierMessages = messages.count > boundedLimit
            let visibleMessages = boundedLimit == 0 ? [] : Array(messages.suffix(boundedLimit))
            return Transcript(messages: visibleMessages, hasEarlierMessages: hasEarlierMessages)
        } catch let failure as AgentSessionFailure {
            throw failure
        } catch {
            throw AgentSessionFailure(message: "无法读取 OpenCode 对话记录：\(error.localizedDescription)")
        }
    }

    nonisolated public func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        guard session.agentID == .openCode, Self.isSafeSessionID(session.id) else { return nil }
        return AgentResumeCommand(
            executable: "opencode",
            arguments: ["--session", session.id],
            workingDirectory: session.projectPath)
    }

    public func archiveSession(_ session: SessionRecord) async throws {
        try Task.checkCancellation()
        let row = try validatedSessionRow(for: session)
        var overrides = try readArchiveMetadata()
        overrides[Self.archiveIdentity(for: row)] = true
        try writeArchiveMetadata(overrides)
    }

    public func unarchiveSession(_ session: SessionRecord) async throws {
        try Task.checkCancellation()
        let row = try validatedSessionRow(for: session)
        var overrides = try readArchiveMetadata()
        // Explicit false overrides OpenCode's native time_archived value.
        overrides[Self.archiveIdentity(for: row)] = false
        try writeArchiveMetadata(overrides)
    }

    public func deleteSession(_ session: SessionRecord) async throws {
        try Task.checkCancellation()
        guard session.agentID == .openCode, Self.isSafeSessionID(session.id) else {
            throw AgentSessionFailure(message: "该会话不是有效的 OpenCode 本机会话。")
        }
        let requestedIdentity = ArchiveIdentity(sessionID: session.id, projectPath: session.projectPath)
        let pendingRoots = pendingLegacyCleanups.compactMap { root, identities in
            root == requestedIdentity || identities.contains(requestedIdentity) ? root : nil
        }
        for root in pendingRoots { try completeLegacyCleanup(for: root) }
        // This call is retrying cleanup for an already-deleted identity. Stop
        // here even if OpenCode has since reused that ID, so the retry cannot
        // fall through and delete the new session.
        if !pendingRoots.isEmpty { return }
        if successfullyDeletedIdentities.contains(requestedIdentity) {
            // The official CLI deletes descendants with their parent. Confirm
            // the ID has not since been reused before treating another target
            // from the same bulk action as an idempotent success.
            guard FileManager.default.fileExists(atPath: databaseURL.path) else { return }
            let matchingRow = try allSessionRows().first {
                $0.id == requestedIdentity.sessionID && $0.directory == requestedIdentity.projectPath
            }
            if matchingRow == nil { return }
            successfullyDeletedIdentities.remove(requestedIdentity)
        }
        let root = try validatedSessionRow(for: session)
        guard Self.isSafeSessionID(root.id) else {
            throw AgentSessionFailure(message: "OpenCode 会话 ID 格式无效，未执行删除。")
        }

        if !root.isV2 {
            // Validate metadata before committing an irreversible database change.
            _ = try readArchiveMetadata()
            if let removedRows = try deleteLegacyOnlySessions(root: root) {
                let identities = Set(removedRows.map(Self.archiveIdentity(for:)))
                successfullyDeletedIdentities.formUnion(identities)
                let cleanupRoot = Self.archiveIdentity(for: root)
                pendingLegacyCleanups[cleanupRoot] = identities
                try completeLegacyCleanup(for: cleanupRoot)
                return
            }
        }

        // Validate all rows before invoking the CLI. OpenCode's documented
        // delete command removes child sessions along with their parent.
        let rows = try allSessionRows()
        let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { preferred, _ in preferred })
        var idsToRemove: Set<String> = [root.id]
        var changed = true
        while changed {
            changed = false
            for row in rows where row.parentID.map(idsToRemove.contains) == true {
                if idsToRemove.insert(row.id).inserted { changed = true }
            }
        }
        let identities = idsToRemove.compactMap { rowsByID[$0] }.map(Self.archiveIdentity(for:))
        // Validate metadata before the irreversible CLI action. Read it again
        // after awaiting the runner so another actor call cannot have its
        // newer archive change overwritten by this stale snapshot.
        _ = try readArchiveMetadata()

        let command = AgentResumeCommand(
            executable: "opencode", arguments: ["session", "delete", root.id],
            workingDirectory: Self.existingWorkingDirectory(preferred: root.directory),
            environment: ["PATH": Self.agentPath()])
        do {
            try await deleteRunner(command)
        } catch {
            throw AgentSessionFailure(message: "OpenCode 删除会话失败：\(error.localizedDescription)")
        }

        successfullyDeletedIdentities.formUnion(identities)
        var overrides = try readArchiveMetadata()
        for identity in identities { overrides.removeValue(forKey: identity) }
        do {
            try writeArchiveMetadata(overrides)
        } catch {
            throw AgentSessionFailure(
                message: "OpenCode 会话已删除，但清理 SessioX 归档状态失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Session database

    private func deleteLegacyOnlySessions(root: OpenCodeSessionRow) throws -> [OpenCodeSessionRow]? {
        let db = try SQLiteDatabase(url: databaseURL, writable: true)
        try db.execute("PRAGMA foreign_keys = ON")
        guard try db.query("PRAGMA foreign_keys").first?["foreign_keys"]?.integer == 1 else {
            throw AgentSessionFailure(message: "无法启用 OpenCode 数据库外键保护，未执行删除。")
        }
        try db.execute("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { try? db.execute("ROLLBACK") } }

        // Recheck provenance under the write lock, including v2 rows that the
        // tolerant session reader may omit because their directory is invalid.
        let v2IDs: Set<String>
        if try db.tableExists("session_v2") {
            v2IDs = Set(try db.query("SELECT id FROM session_v2").compactMap { $0["id"]?.string })
        } else {
            v2IDs = []
        }
        guard !root.isV2, !v2IDs.contains(root.id) else { return nil }
        guard try db.tableExists("session") else {
            throw AgentSessionFailure(message: "OpenCode 旧会话表不存在，未执行本地删除。")
        }
        let legacyRows = try Self.readSessions(table: "session", database: db)
        guard let currentRoot = legacyRows.first(where: { $0.id == root.id }),
            currentRoot.directory == root.directory
        else {
            throw AgentSessionFailure(message: "OpenCode 旧会话归属已变化，未执行本地删除。")
        }
        let candidates = legacyRows.filter {
            $0.directory == root.directory && !v2IDs.contains($0.id)
        }
        var ids: Set<String> = [root.id]
        var changed = true
        while changed {
            changed = false
            for row in candidates where row.parentID.map(ids.contains) == true {
                if ids.insert(row.id).inserted { changed = true }
            }
        }
        let removedRows = candidates.filter { ids.contains($0.id) }
        // Explicitly clean only legacy tables as older schemas may lack FKs.
        // With real OpenCode FKs enabled, cascades also enforce integrity.
        let hasMessages = try db.tableExists("message")
        let hasParts = try db.tableExists("part")
        let hasTodos = try db.tableExists("todo")
        let hasShares = try db.tableExists("session_share")
        for id in ids.sorted() {
            if hasParts {
                if hasMessages {
                    try db.execute(
                        "DELETE FROM part WHERE message_id IN (SELECT id FROM message WHERE session_id = ?)",
                        parameters: [id])
                }
                if try db.columns(in: "part").contains("session_id") {
                    try db.execute("DELETE FROM part WHERE session_id = ?", parameters: [id])
                }
            }
            if hasMessages { try db.execute("DELETE FROM message WHERE session_id = ?", parameters: [id]) }
            if hasTodos { try db.execute("DELETE FROM todo WHERE session_id = ?", parameters: [id]) }
            if hasShares { try db.execute("DELETE FROM session_share WHERE session_id = ?", parameters: [id]) }
            try db.execute("DELETE FROM session WHERE id = ?", parameters: [id])
        }
        try Task.checkCancellation()
        try db.execute("COMMIT")
        committed = true
        return removedRows
    }

    private func completeLegacyCleanup(for root: ArchiveIdentity) throws {
        guard let pending = pendingLegacyCleanups[root] else { return }
        do {
            // Read raw IDs, including rows omitted by the tolerant session reader.
            // Reused IDs permanently leave this old cleanup batch so their new
            // sidecars and archive state cannot be removed by a later retry.
            let db = try SQLiteDatabase(url: databaseURL)
            var liveIDs: Set<String> = []
            for table in ["session", "session_v2"] where try db.tableExists(table) {
                liveIDs.formUnion(try db.query("SELECT id FROM \(table)").compactMap { $0["id"]?.string })
            }
            let identities = Set(pending.filter { !liveIDs.contains($0.sessionID) })
            pendingLegacyCleanups[root] = identities
            guard !identities.isEmpty else {
                pendingLegacyCleanups.removeValue(forKey: root)
                return
            }
            var failures: [String] = []
            do {
                try removeLegacySessionDiffs(sessionIDs: identities.map(\.sessionID))
            } catch {
                failures.append("session_diff 文件：\(error.localizedDescription)")
            }
            do {
                var overrides = try readArchiveMetadata()
                for identity in identities { overrides.removeValue(forKey: identity) }
                try writeArchiveMetadata(overrides)
            } catch {
                failures.append("SessioX 归档状态：\(error.localizedDescription)")
            }
            guard failures.isEmpty else {
                throw AgentSessionFailure(message: failures.joined(separator: "；"))
            }
            pendingLegacyCleanups.removeValue(forKey: root)
        } catch {
            throw AgentSessionFailure(
                message: "OpenCode 会话已从数据库删除，但清理失败：\(error.localizedDescription)")
        }
    }

    private func removeLegacySessionDiffs(sessionIDs: [String]) throws {
        // Resolve the trusted database parent, then reject symlinks at each
        // storage component before inspecting or removing any sidecar file.
        var directory = databaseURL.deletingLastPathComponent().resolvingSymlinksInPath()
        for component in ["storage", "session_diff"] {
            directory.appendPathComponent(component, isDirectory: true)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                    throw AgentSessionFailure(message: "\(component) 不是普通目录，未清理 sidecar。")
                }
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
            {
                return
            }
        }
        var failures: [String] = []
        for id in sessionIDs {
            guard Self.isSafeSessionID(id) else { continue }
            let file = directory.appendingPathComponent(id + ".json")
            do {
                // Remove exact filenames only; absent sidecars are normal.
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    failures.append("\(file.lastPathComponent)：不是普通 sidecar 文件")
                    continue
                }
                try FileManager.default.removeItem(at: file)
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
            {
                continue
            } catch {
                failures.append("\(file.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            throw AgentSessionFailure(message: failures.joined(separator: "；"))
        }
    }

    private func allSessionRows() throws -> [OpenCodeSessionRow] {
        let db = try SQLiteDatabase(url: databaseURL)
        var rows: [OpenCodeSessionRow] = []
        for table in ["session_v2", "session"] where try db.tableExists(table) {
            rows.append(contentsOf: try Self.readSessions(table: table, database: db))
        }
        return rows
    }

    private func hasSessionTables() throws -> Bool {
        let db = try SQLiteDatabase(url: databaseURL)
        return try db.tableExists("session_v2") || db.tableExists("session")
    }

    private static func readSessions(table: String, database: SQLiteDatabase) throws -> [OpenCodeSessionRow] {
        let columns = try database.columns(in: table)
        let wanted = [
            "id", "directory", "title", "summary", "time_created", "time_updated", "time_archived", "model",
            "parent_id", "branch",
        ]
        let projection = wanted.map { column in
            columns.contains(column) ? "\(column) AS \(column)" : "NULL AS \(column)"
        }.joined(separator: ", ")
        let query = "SELECT \(projection) FROM \(table)"
        return try database.query(query).compactMap { result in
            guard let id = result["id"]?.string, Self.isSafeSessionID(id),
                let directory = result["directory"]?.string, directory.hasPrefix("/")
            else { return nil }
            return OpenCodeSessionRow(
                id: id,
                directory: ProjectPath.canonical(directory),
                title: result["title"]?.string ?? "",
                summary: result["summary"]?.string ?? "",
                createdAt: Self.date(from: result["time_created"]) ?? Date(timeIntervalSince1970: 0),
                updatedAt: Self.date(from: result["time_updated"]) ?? Self.date(from: result["time_created"])
                    ?? Date(timeIntervalSince1970: 0),
                archived: Self.date(from: result["time_archived"]) != nil,
                model: result["model"]?.string ?? "",
                parentID: result["parent_id"]?.string,
                branch: result["branch"]?.string ?? "",
                isV2: table == "session_v2")
        }
    }

    private func validatedSessionRow(for session: SessionRecord) throws -> OpenCodeSessionRow {
        guard session.agentID == .openCode else {
            throw AgentSessionFailure(message: "该会话不属于 OpenCode。")
        }
        guard Self.isSafeSessionID(session.id) else {
            throw AgentSessionFailure(message: "OpenCode 会话 ID 格式无效。")
        }
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            throw AgentSessionFailure(message: "找不到 OpenCode 本机会话数据库，未执行操作。")
        }
        let rows = try allSessionRows().filter { $0.id == session.id }
        guard let row = rows.first else {
            throw AgentSessionFailure(message: "OpenCode 数据库中不存在该会话，未执行操作。")
        }
        guard row.directory == ProjectPath.canonical(session.projectPath) else {
            throw AgentSessionFailure(message: "OpenCode 会话与所选项目不匹配，未执行操作。")
        }
        return row
    }

    private func makeSession(_ row: OpenCodeSessionRow, overrides: [ArchiveIdentity: Bool]) -> SessionRecord {
        let nativeArchive = row.archived
        let archived = overrides[Self.archiveIdentity(for: row)] ?? nativeArchive
        return SessionRecord(
            id: row.id,
            projectPath: row.directory,
            title: row.title,
            preview: row.summary,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
            model: row.model,
            branch: row.branch,
            source: "opencode",
            historyMode: row.isV2 ? "opencode-v2" : "opencode-legacy",
            isArchived: archived,
            agentID: .openCode,
            isSubagent: row.parentID != nil)
    }

    // MARK: - Transcript

    private func loadMessageRows(sessionID: String, database: SQLiteDatabase) throws -> [OpenCodeMessageRow] {
        var byID: [String: OpenCodeMessageRow] = [:]
        for table in ["session_message", "message"] where try database.tableExists(table) {
            let columns = try database.columns(in: table)
            guard columns.contains("session_id"), columns.contains("id") else { continue }
            let wanted = ["id", "session_id", "type", "seq", "time_created", "data"]
            let projection = wanted.map { column in
                columns.contains(column) ? "\(column) AS \(column)" : "NULL AS \(column)"
            }.joined(separator: ", ")
            let sql = "SELECT \(projection) FROM \(table) WHERE session_id = ?"
            for result in try database.query(sql, parameters: [sessionID]) {
                guard let id = result["id"]?.string else { continue }
                let row = OpenCodeMessageRow(
                    id: id,
                    role: result["type"]?.string,
                    sequence: result["seq"]?.integer,
                    timestamp: Self.date(from: result["time_created"]),
                    data: Self.json(from: result["data"]),
                    isV2: table == "session_message")
                if let current = byID[id], current.isV2 { continue }
                byID[id] = row
            }
        }
        return Array(byID.values)
    }

    private func loadPartRows(sessionID: String, database: SQLiteDatabase) throws -> [String: [OpenCodePartRow]] {
        var v2Parts: [String: [OpenCodePartRow]] = [:]
        var legacyParts: [String: [OpenCodePartRow]] = [:]
        for table in ["session_part", "part"] where try database.tableExists(table) {
            let columns = try database.columns(in: table)
            guard columns.contains("session_id"), columns.contains("message_id") else { continue }
            let wanted = [
                "id", "message_id", "session_id", "ordinal", "type", "call_id", "data", "text", "tool", "name",
                "time_created",
            ]
            let projection = wanted.map { column in
                columns.contains(column) ? "\(column) AS \(column)" : "NULL AS \(column)"
            }.joined(separator: ", ")
            for result in try database.query(
                "SELECT \(projection) FROM \(table) WHERE session_id = ?", parameters: [sessionID])
            {
                guard let messageID = result["message_id"]?.string else { continue }
                let part = OpenCodePartRow(
                    messageID: messageID,
                    identifier: result["id"]?.string,
                    ordinal: result["ordinal"]?.integer ?? 0,
                    type: result["type"]?.string,
                    callID: result["call_id"]?.string,
                    data: Self.json(from: result["data"]),
                    text: result["text"]?.string,
                    tool: result["tool"]?.string ?? result["name"]?.string,
                    isV2: table == "session_part")
                if table == "session_part" {
                    v2Parts[messageID, default: []].append(part)
                } else {
                    legacyParts[messageID, default: []].append(part)
                }
            }
        }
        for (messageID, values) in legacyParts where v2Parts[messageID] == nil {
            v2Parts[messageID] = values
        }
        for key in v2Parts.keys {
            v2Parts[key]?.sort { left, right in
                if left.isV2, right.isV2 { return left.ordinal < right.ordinal }
                return (left.identifier ?? "") < (right.identifier ?? "")
            }
        }
        return v2Parts
    }

    private static func transcriptMessages(
        from row: OpenCodeMessageRow, parts: [OpenCodePartRow], includeTools: Bool
    ) -> [SessionMessage] {
        let roleName = row.role ?? row.data["role"].string ?? ""
        let role: MessageRole
        switch roleName.lowercased() {
        case "user": role = .user
        case "assistant": role = .assistant
        default: return []
        }
        let timestamp = row.timestamp ?? date(from: row.data["time"]["created"])
        var textParts: [String] = []
        var textRunStart: Int?
        var textRunID: String?
        var orderedMessages: [(Int, SessionMessage)] = []

        func flushTextRun() {
            guard let order = textRunStart, let id = textRunID, !textParts.isEmpty else { return }
            orderedMessages.append(
                (
                    order,
                    SessionMessage(
                        id: "\(row.id)-\(id)", role: role, text: textParts.joined(separator: "\n"),
                        timestamp: timestamp, kind: "text")
                ))
            textParts.removeAll(keepingCapacity: true)
            textRunStart = nil
            textRunID = nil
        }

        for (index, part) in parts.enumerated() {
            let partType = part.type ?? part.data["type"].string ?? ""
            switch partType.lowercased() {
            case "text":
                let text = part.text ?? part.data["text"].string ?? ""
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if textRunStart == nil {
                        textRunStart = index
                        textRunID = part.isV2 ? "part-\(part.ordinal)" : "part-\(part.identifier ?? String(index))"
                    }
                    textParts.append(text)
                }
            case "reasoning":
                flushTextRun()
                let text = part.text ?? part.data["text"].string ?? ""
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    orderedMessages.append(
                        (
                            index,
                            SessionMessage(
                                id:
                                    "\(row.id)-part-\(part.isV2 ? String(part.ordinal) : part.identifier ?? String(index))",
                                role: .assistant, text: text, timestamp: timestamp,
                                kind: "reasoning")
                        ))
                }
            case "tool", "tool_call", "tool_use":
                flushTextRun()
                guard includeTools else { continue }
                let toolName = part.tool ?? part.data["tool"].string ?? part.data["name"].string ?? "tool"
                let toolID = part.callID ?? part.data["callID"].string ?? "\(row.id)-\(part.ordinal)"
                orderedMessages.append(
                    (
                        index,
                        SessionMessage(
                            id: toolID, role: .tool, text: "工具：\(toolName)", timestamp: timestamp, kind: "tool")
                    ))
            default:
                flushTextRun()
                continue
            }
        }
        flushTextRun()
        var result = orderedMessages.sorted { $0.0 < $1.0 }.map(\.1)
        if result.isEmpty {
            let content = row.data["content"]
            if let text = content.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(SessionMessage(id: row.id, role: role, text: text, timestamp: timestamp, kind: "text"))
            } else {
                for (index, item) in content.array.enumerated() {
                    let type = item["type"].string?.lowercased() ?? ""
                    if type == "text", let text = item["text"].string,
                        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        if let lastIndex = result.indices.last, result[lastIndex].kind == "text" {
                            let last = result.removeLast()
                            result.append(
                                SessionMessage(
                                    id: last.id, role: last.role, text: last.text + "\n" + text,
                                    timestamp: last.timestamp, kind: last.kind))
                        } else {
                            result.append(
                                SessionMessage(
                                    id: "\(row.id)-content-\(index)", role: role, text: text,
                                    timestamp: timestamp, kind: "text"))
                        }
                    } else if type == "reasoning", let text = item["text"].string,
                        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        result.append(
                            SessionMessage(
                                id: "\(row.id)-content-\(index)", role: .assistant, text: text,
                                timestamp: timestamp, kind: "reasoning"))
                    } else if includeTools, ["tool", "tool_call", "tool_use"].contains(type) {
                        let name = item["tool"].string ?? item["name"].string ?? "tool"
                        let callID = item["callID"].string ?? "\(row.id)-content-\(index)"
                        result.append(
                            SessionMessage(
                                id: callID, role: .tool, text: "工具：\(name)", timestamp: timestamp, kind: "tool"))
                    }
                }
            }
        }
        return result
    }

    private static func messageOrder(_ left: OpenCodeMessageRow, _ right: OpenCodeMessageRow) -> Bool {
        if left.isV2, right.isV2, let leftSequence = left.sequence, let rightSequence = right.sequence,
            leftSequence != rightSequence
        {
            return leftSequence < rightSequence
        }
        if left.timestamp != right.timestamp {
            return (left.timestamp ?? .distantPast) < (right.timestamp ?? .distantPast)
        }
        return left.id < right.id
    }

    // MARK: - SessioX archive metadata

    private func readArchiveMetadata() throws -> [ArchiveIdentity: Bool] {
        guard FileManager.default.fileExists(atPath: archiveMetadataURL.path) else { return [:] }
        do {
            let data = try Data(contentsOf: archiveMetadataURL)
            let metadata = try JSONDecoder().decode(ArchiveMetadata.self, from: data)
            guard metadata.version == 1 else {
                throw AgentSessionFailure(message: "OpenCode 归档数据版本不受支持。")
            }
            return Dictionary(
                metadata.overrides.map { ($0.identity, $0.isArchived) }, uniquingKeysWith: { _, last in last })
        } catch let failure as AgentSessionFailure {
            throw failure
        } catch {
            throw AgentSessionFailure(message: "OpenCode 归档数据无法读取：\(error.localizedDescription)")
        }
    }

    private func writeArchiveMetadata(_ overrides: [ArchiveIdentity: Bool]) throws {
        do {
            let parentDirectory = archiveMetadataURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
            let entries = overrides.map { ArchiveOverride(identity: $0.key, isArchived: $0.value) }
                .sorted { left, right in
                    if left.identity.sessionID != right.identity.sessionID {
                        return left.identity.sessionID < right.identity.sessionID
                    }
                    return left.identity.projectPath < right.identity.projectPath
                }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(ArchiveMetadata(version: 1, overrides: entries)).write(
                to: archiveMetadataURL, options: .atomic)
        } catch {
            throw AgentSessionFailure(message: "OpenCode 归档数据保存失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Paths and JSON

    private static func defaultDatabaseURL() -> URL {
        let environment = ProcessInfo.processInfo.environment
        let dataRoot: URL
        if let configured = environment["XDG_DATA_HOME"], !configured.isEmpty {
            dataRoot = URL(fileURLWithPath: (configured as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            dataRoot = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/share", isDirectory: true)
        }
        return dataRoot.appendingPathComponent("opencode/opencode.db")
    }

    private static func defaultArchiveMetadataURL() -> URL {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return support.appendingPathComponent("SessioX/OpenCodeArchive.json")
    }

    private static func standardized(_ url: URL) -> URL {
        URL(fileURLWithPath: (url.path as NSString).expandingTildeInPath).standardizedFileURL
    }

    private static func archiveIdentity(for row: OpenCodeSessionRow) -> ArchiveIdentity {
        ArchiveIdentity(sessionID: row.id, projectPath: row.directory)
    }

    private static func isSafeSessionID(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != "..", !value.hasPrefix("-") else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122) || scalar == "-" || scalar == "_"
        }
    }

    private static func json(from value: SQLiteValue?) -> JSONValue {
        guard let string = value?.string, let data = string.data(using: .utf8),
            let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return .null }
        return json
    }

    private static func date(from value: SQLiteValue?) -> Date? {
        guard let value else { return nil }
        if let number = value.number, number.isFinite {
            // OpenCode writes JavaScript epoch milliseconds; small fixture or
            // legacy values in epoch seconds are accepted as well.
            let seconds = abs(number) >= 100_000_000_000 ? number / 1_000 : number
            return Date(timeIntervalSince1970: seconds)
        }
        guard let string = value.string else { return nil }
        if let numeric = Double(string), numeric.isFinite {
            let seconds = abs(numeric) >= 100_000_000_000 ? numeric / 1_000 : numeric
            return Date(timeIntervalSince1970: seconds)
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: string) { return parsed }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }

    private static func date(from value: JSONValue) -> Date? {
        switch value {
        case .number(let number):
            guard number.isFinite else { return nil }
            let seconds = abs(number) >= 100_000_000_000 ? number / 1_000 : number
            return Date(timeIntervalSince1970: seconds)
        case .string(let string):
            if let numeric = Double(string), numeric.isFinite {
                let seconds = abs(numeric) >= 100_000_000_000 ? numeric / 1_000 : numeric
                return Date(timeIntervalSince1970: seconds)
            }
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let parsed = fractional.date(from: string) { return parsed }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            return standard.date(from: string)
        default:
            return nil
        }
    }

    // MARK: - Official CLI delete

    private static func agentPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inherited = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let nvmRoot = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        let nvmBins =
            ((try? FileManager.default.contentsOfDirectory(
                at: nvmRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
            .map { $0.appendingPathComponent("bin").path }
        return
            ([
                home.appendingPathComponent(".local/bin").path,
                home.appendingPathComponent(".npm-global/bin").path,
            ]
            + nvmBins + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", inherited])
            .filter { !$0.isEmpty }.joined(separator: ":")
    }

    private static func existingWorkingDirectory(preferred path: String) -> String {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return path
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }

    private static func runProcess(_ command: AgentResumeCommand) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard let executableURL = executableURL(for: command) else {
                        throw AgentSessionFailure(message: "找不到 OpenCode 命令，请确认已安装并可从 PATH 启动。")
                    }
                    let process = Process()
                    process.executableURL = executableURL
                    process.arguments = command.arguments
                    process.currentDirectoryURL = URL(fileURLWithPath: command.workingDirectory, isDirectory: true)
                    var environment = ProcessInfo.processInfo.environment
                    environment.merge(command.environment) { _, supplied in supplied }
                    process.environment = environment
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    process.waitUntilExit()
                    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                        throw AgentSessionFailure(message: "OpenCode 命令退出状态 \(process.terminationStatus)。")
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func executableURL(for command: AgentResumeCommand) -> URL? {
        if command.executable.contains("/") {
            let candidate = URL(fileURLWithPath: command.executable)
            return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
        }
        let path = command.environment["PATH"] ?? ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":").map(String.init) {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(command.executable)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

private struct OpenCodeSessionRow {
    let id: String
    let directory: String
    let title: String
    let summary: String
    let createdAt: Date
    let updatedAt: Date
    let archived: Bool
    let model: String
    let parentID: String?
    let branch: String
    let isV2: Bool
}

private struct OpenCodeMessageRow {
    let id: String
    let role: String?
    let sequence: Int64?
    let timestamp: Date?
    let data: JSONValue
    let isV2: Bool
}

private struct OpenCodePartRow {
    let messageID: String
    let identifier: String?
    let ordinal: Int64
    let type: String?
    let callID: String?
    let data: JSONValue
    let text: String?
    let tool: String?
    let isV2: Bool
}

private struct ArchiveIdentity: Codable, Hashable, Sendable {
    let sessionID: String
    let projectPath: String

    init(sessionID: String, projectPath: String) {
        self.sessionID = sessionID
        self.projectPath = ProjectPath.canonical(projectPath)
    }
}

private struct ArchiveOverride: Codable {
    let identity: ArchiveIdentity
    let isArchived: Bool
}

private struct ArchiveMetadata: Codable {
    let version: Int
    let overrides: [ArchiveOverride]
}

private enum SQLiteValue: Sendable {
    case text(String)
    case integer(Int64)
    case real(Double)
    case null

    var string: String? {
        if case .text(let value) = self { return value }
        if case .integer(let value) = self { return String(value) }
        if case .real(let value) = self { return String(value) }
        return nil
    }
    var integer: Int64? {
        switch self {
        case .integer(let value): return value
        case .real(let value): return Int64(exactly: value)
        case .text(let value): return Int64(value)
        case .null: return nil
        }
    }
    var number: Double? {
        switch self {
        case .integer(let value): return Double(value)
        case .real(let value): return value
        case .text(let value): return Double(value)
        case .null: return nil
        }
    }
}

private final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(url: URL, writable: Bool = false) throws {
        var database: OpaquePointer?
        // Never create a missing database, even on the narrow legacy write path.
        let flags = (writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_NOMUTEX
        let result = sqlite3_open_v2(url.path, &database, flags, nil)
        guard result == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite 无法打开数据库"
            if let database { sqlite3_close(database) }
            throw AgentSessionFailure(message: message)
        }
        handle = database
        sqlite3_busy_timeout(database, 2_500)
    }

    deinit {
        if let handle { sqlite3_close(handle) }
    }

    func tableExists(_ name: String) throws -> Bool {
        try query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?", parameters: [name]).isEmpty
            == false
    }

    func columns(in table: String) throws -> Set<String> {
        // Callers only supply fixed OpenCode table names, never user input.
        try query("PRAGMA table_info(\(table))").compactMap { $0["name"]?.string }.reduce(into: Set<String>()) {
            $0.insert($1)
        }
    }

    func execute(_ sql: String, parameters: [String] = []) throws {
        _ = try query(sql, parameters: parameters)
    }

    func query(_ sql: String, parameters: [String] = []) throws -> [[String: SQLiteValue]] {
        guard let handle else { throw AgentSessionFailure(message: "SQLite 连接已关闭。") }
        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepareResult == SQLITE_OK, let statement else { throw failure() }
        defer { sqlite3_finalize(statement) }

        for (offset, value) in parameters.enumerated() {
            let result = value.withCString { pointer in
                sqlite3_bind_text(statement, Int32(offset + 1), pointer, -1, Self.transient)
            }
            guard result == SQLITE_OK else { throw failure() }
        }

        var rows: [[String: SQLiteValue]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw failure() }
            var row: [String: SQLiteValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                guard let namePointer = sqlite3_column_name(statement, index) else { continue }
                let name = String(cString: namePointer)
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER: row[name] = .integer(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(statement, index))
                case SQLITE_TEXT:
                    if let pointer = sqlite3_column_text(statement, index) {
                        row[name] = .text(String(cString: pointer))
                    } else {
                        row[name] = .null
                    }
                default: row[name] = .null
                }
            }
            rows.append(row)
        }
    }

    private func failure() -> AgentSessionFailure {
        let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "未知 SQLite 错误"
        return AgentSessionFailure(message: message)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
