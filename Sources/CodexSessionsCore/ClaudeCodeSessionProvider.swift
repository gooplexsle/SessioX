import Foundation

/// Reads Claude Code's local JSONL transcripts without changing them.
public actor ClaudeCodeSessionProvider: AgentSessionProvider {
    public let configDirectory: URL

    public init(configDirectory: URL? = nil) {
        if let configDirectory {
            self.configDirectory = Self.standardized(configDirectory)
        } else if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            self.configDirectory = Self.standardized(URL(fileURLWithPath: configured, isDirectory: true))
        } else {
            self.configDirectory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".claude", isDirectory: true)
        }
    }

    nonisolated public var descriptor: AgentDescriptor {
        AgentDescriptor(
            id: .claudeCode,
            displayName: AgentID.claudeCode.displayName,
            symbol: "sparkle",
            capabilities: [.readSessions, .viewTranscript, .resume])
    }

    public func loadSessions(showSubagents: Bool = false) async throws -> SessionSnapshot {
        _ = showSubagents
        let projectsDirectory = configDirectory.appendingPathComponent("projects", isDirectory: true)
        var warnings: [String] = []
        guard FileManager.default.fileExists(atPath: projectsDirectory.path) else {
            return SessionSnapshot(sessions: [], source: "Claude Code local transcripts")
        }

        let projectDirectories: [URL]
        do {
            projectDirectories = try FileManager.default.contentsOfDirectory(
                at: projectsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        } catch {
            return SessionSnapshot(
                sessions: [], warnings: ["无法读取 Claude Code 本机会话目录。"], source: "Claude Code local transcripts")
        }

        var sessions: [SessionRecord] = []
        for projectDirectory in projectDirectories {
            try Task.checkCancellation()
            let transcriptFiles: [URL]
            do {
                transcriptFiles = try FileManager.default.contentsOfDirectory(
                    at: projectDirectory,
                    includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ).filter {
                    $0.pathExtension.lowercased() == "jsonl"
                        && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                        && !$0.deletingPathExtension().lastPathComponent.hasPrefix("agent-")
                }
            } catch {
                warnings.append("部分 Claude Code 项目会话目录无法读取。")
                continue
            }

            for fileURL in transcriptFiles {
                try Task.checkCancellation()
                do {
                    let summary = try Self.summarize(fileURL)
                    if let session = summary.session { sessions.append(session) }
                    if summary.hasMalformedLines { warnings.append("部分 Claude Code 会话记录包含无法读取的行，已跳过。") }
                } catch {
                    warnings.append("部分 Claude Code 会话文件无法读取，已跳过。")
                }
            }
        }

        var sessionsByID: [String: SessionRecord] = [:]
        for session in sessions {
            if let existing = sessionsByID[session.id], existing.updatedAt >= session.updatedAt { continue }
            sessionsByID[session.id] = session
        }
        let uniqueSessions = sessionsByID.values.sorted { left, right in
            left.updatedAt == right.updatedAt ? left.id < right.id : left.updatedAt > right.updatedAt
        }
        return SessionSnapshot(
            sessions: uniqueSessions,
            warnings: Array(Set(warnings)).sorted(),
            source: "Claude Code local transcripts")
    }

    public func loadTranscript(
        for session: SessionRecord, includeTools: Bool = false, limit: Int = 200
    ) async throws -> Transcript {
        guard session.agentID == .claudeCode else {
            throw AgentSessionFailure(message: "该会话不属于 Claude Code。")
        }
        try Task.checkCancellation()
        guard let fileURL = Self.transcriptURL(for: session.id, in: configDirectory) else {
            throw AgentSessionFailure(message: "找不到对应的 Claude Code 本机会话文件。")
        }

        var messages: [SessionMessage] = []
        var malformedLines = false
        try Self.forEachLine(in: fileURL) { line in
            guard !line.isEmpty else { return }
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: line) else {
                malformedLines = true
                return
            }
            messages.append(contentsOf: Self.messages(from: entry, includeTools: includeTools))
        }

        let boundedLimit = max(0, limit)
        let hasEarlierMessages = messages.count > boundedLimit
        if boundedLimit == 0 {
            messages = []
        } else if messages.count > boundedLimit {
            messages = Array(messages.suffix(boundedLimit))
        }
        return Transcript(
            messages: messages,
            hasEarlierMessages: hasEarlierMessages,
            warnings: malformedLines ? ["部分 Claude Code 对话记录无法读取，已跳过。"] : [])
    }

    nonisolated public func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        guard session.agentID == .claudeCode else { return nil }
        return AgentResumeCommand(
            executable: "claude",
            arguments: ["--resume", session.id],
            workingDirectory: session.projectPath)
    }

    private static func standardized(_ url: URL) -> URL {
        let path = (url.path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    private static func transcriptURL(for sessionID: String, in configDirectory: URL) -> URL? {
        let projectsDirectory = configDirectory.appendingPathComponent("projects", isDirectory: true)
        guard
            let projectDirectories = try? FileManager.default.contentsOfDirectory(
                at: projectsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else { return nil }

        for projectDirectory in projectDirectories
        where (try? projectDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let candidate = projectDirectory.appendingPathComponent(sessionID).appendingPathExtension("jsonl")
            if FileManager.default.isReadableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private static func summarize(_ fileURL: URL) throws -> (session: SessionRecord?, hasMalformedLines: Bool) {
        let sessionID = fileURL.deletingPathExtension().lastPathComponent
        var projectPath: String?
        var createdAt: Date?
        var updatedAt: Date?
        var title = ""
        var preview = ""
        var model = ""
        var branch = ""
        var malformedLines = false

        try forEachLine(in: fileURL) { line in
            guard !line.isEmpty else { return }
            guard let entry = try? JSONDecoder().decode(JSONValue.self, from: line) else {
                malformedLines = true
                return
            }
            if let cwd = entry["cwd"].string, cwd.hasPrefix("/"), projectPath == nil {
                projectPath = ProjectPath.canonical(cwd)
            }
            if let gitBranch = entry["gitBranch"].string, !gitBranch.isEmpty { branch = gitBranch }
            guard entry["isSidechain"].bool != true else { return }
            guard let timestamp = Self.date(from: entry["timestamp"]) else { return }
            if createdAt.map({ timestamp < $0 }) ?? true { createdAt = timestamp }
            if updatedAt.map({ timestamp > $0 }) ?? true { updatedAt = timestamp }

            let messageType = entry["type"].string
            let message = entry["message"]
            if model.isEmpty, let foundModel = message["model"].string { model = foundModel }
            let text = Self.text(in: message["content"])
            guard !text.isEmpty else { return }
            if messageType == "user", title.isEmpty { title = text }
            if messageType == "user" || messageType == "assistant" { preview = text }
        }

        guard let projectPath else { return (nil, malformedLines) }
        let fileDate =
            (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? Date(timeIntervalSince1970: 0)
        let created = createdAt ?? fileDate
        let updated = updatedAt ?? fileDate
        let record = SessionRecord(
            id: sessionID,
            projectPath: projectPath,
            title: String(title.prefix(120)),
            preview: String(preview.prefix(240)),
            createdAt: created,
            updatedAt: updated,
            model: model,
            branch: branch,
            source: "claude-code",
            historyMode: "claude-jsonl",
            agentID: .claudeCode)
        return (record, malformedLines)
    }

    private static func messages(from entry: JSONValue, includeTools: Bool) -> [SessionMessage] {
        guard entry["isSidechain"].bool != true,
            let type = entry["type"].string,
            type == "user" || type == "assistant"
        else { return [] }

        let role: MessageRole = type == "user" ? .user : .assistant
        let timestamp = date(from: entry["timestamp"])
        let message = entry["message"]
        let entryID = entry["uuid"].string ?? "entry-\(timestamp?.timeIntervalSince1970 ?? 0)"
        let content = message["content"]
        if let text = content.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [SessionMessage(id: entryID, role: role, text: text, timestamp: timestamp, kind: "text")]
        }

        var result: [SessionMessage] = []
        for (index, block) in content.array.enumerated() {
            switch block["type"].string {
            case "text":
                guard let text = block["text"].string,
                    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { continue }
                result.append(
                    SessionMessage(
                        id: "\(entryID)-\(index)", role: role, text: text, timestamp: timestamp, kind: "text"))
            case "tool_use" where includeTools:
                let toolName = block["name"].string ?? "tool"
                let toolID = block["id"].string ?? "\(entryID)-\(index)"
                result.append(
                    SessionMessage(
                        id: toolID, role: .tool, text: "使用工具：\(toolName)", timestamp: timestamp, kind: "tool"))
            default:
                continue
            }
        }
        return result
    }

    private static func text(in content: JSONValue) -> String {
        if let text = content.string { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return content.array.compactMap { block -> String? in
            guard block["type"].string == "text" else { return nil }
            return block["text"].string
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func date(from value: JSONValue) -> Date? {
        if let seconds = value.number, seconds.isFinite { return Date(timeIntervalSince1970: seconds) }
        guard let string = value.string else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: string) { return parsed }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }

    private static func forEachLine(in fileURL: URL, _ visit: (Data) -> Void) throws {
        let file = try FileHandle(forReadingFrom: fileURL)
        defer { try? file.close() }
        var pending = Data()
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 10) {
                visit(Data(pending[..<newline]))
                pending.removeSubrange(...newline)
            }
            guard pending.count <= 8 * 1024 * 1024 else {
                throw AgentSessionFailure(message: "Claude Code 会话文件包含超长记录，已停止读取。")
            }
        }
        if !pending.isEmpty { visit(pending) }
    }
}
