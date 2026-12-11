import Foundation

/// Reads Claude Code's local JSONL transcripts and stores SessioX-only archive state.
public actor ClaudeCodeSessionProvider: ForceDeletingAgentSessionProvider {
    public let configDirectory: URL
    public let archiveMetadataURL: URL
    private let trashItem: @Sendable (URL) throws -> Void
    /// Summary data is kept in memory for the lifetime of this provider. Claude's
    /// transcript directory still gets enumerated on every refresh so newly
    /// created and deleted sessions are observed, but unchanged JSONL files do
    /// not need to be decoded again.
    private var summaryCache: [String: CachedSummary] = [:]

    private struct FileFingerprint: Hashable, Sendable {
        let path: String
        let size: Int64
        let modificationDate: Date?
        let resourceIdentifier: Data?
    }

    private struct CachedSummary: Sendable {
        let fingerprint: FileFingerprint
        let session: SessionRecord?
        let hasMalformedLines: Bool
    }

    public init(
        configDirectory: URL? = nil,
        archiveMetadataURL: URL? = nil,
        trashItem: (@Sendable (URL) throws -> Void)? = nil
    ) {
        if let configDirectory {
            self.configDirectory = Self.standardized(configDirectory)
        } else if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            self.configDirectory = Self.standardized(URL(fileURLWithPath: configured, isDirectory: true))
        } else {
            self.configDirectory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".claude", isDirectory: true)
        }
        if let archiveMetadataURL {
            self.archiveMetadataURL = Self.standardized(archiveMetadataURL)
        } else {
            let applicationSupport =
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                    "Library/Application Support", isDirectory: true)
            self.archiveMetadataURL =
                applicationSupport
                .appendingPathComponent("SessioX", isDirectory: true)
                .appendingPathComponent("ClaudeCodeArchive.json")
        }
        self.trashItem =
            trashItem ?? { url in
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
    }

    nonisolated public var descriptor: AgentDescriptor {
        AgentDescriptor(
            id: .claudeCode,
            displayName: AgentID.claudeCode.displayName,
            symbol: "sparkle",
            capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete])
    }

    public func loadSessions(showSubagents: Bool = false) async throws -> SessionSnapshot {
        _ = showSubagents
        let archivedSessions = try readArchiveMetadata().archivedSessions
        let projectsDirectory = configDirectory.appendingPathComponent("projects", isDirectory: true)
        var warnings: [String] = []
        guard FileManager.default.fileExists(atPath: projectsDirectory.path) else {
            summaryCache.removeAll(keepingCapacity: true)
            return SessionSnapshot(sessions: [], source: "Claude Code local transcripts")
        }

        let projectDirectories: [URL]
        do {
            projectDirectories = try FileManager.default.contentsOfDirectory(
                at: projectsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).filter {
                let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink != true
            }
        } catch {
            return SessionSnapshot(
                sessions: [], warnings: ["无法读取 Claude Code 本机会话目录。"], source: "Claude Code local transcripts")
        }

        var sessions: [SessionRecord] = []
        var discoveredKeys = Set<String>()
        for projectDirectory in projectDirectories {
            try Task.checkCancellation()
            let transcriptFiles: [URL]
            do {
                transcriptFiles = try FileManager.default.contentsOfDirectory(
                    at: projectDirectory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ).filter {
                    $0.pathExtension.lowercased() == "jsonl"
                        && (try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile)
                            == true
                        && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
                        && !$0.deletingPathExtension().lastPathComponent.hasPrefix("agent-")
                }
            } catch {
                warnings.append("部分 Claude Code 项目会话目录无法读取。")
                continue
            }

            for fileURL in transcriptFiles {
                try Task.checkCancellation()
                do {
                    let cacheKey = Self.cacheKey(for: fileURL)
                    discoveredKeys.insert(cacheKey)
                    let fingerprint = try Self.fileFingerprint(for: fileURL)
                    let summary: CachedSummary
                    if let cached = summaryCache[cacheKey], cached.fingerprint == fingerprint {
                        summary = cached
                    } else {
                        let parsed = try Self.summarize(fileURL)
                        summary = CachedSummary(
                            fingerprint: fingerprint,
                            session: parsed.session,
                            hasMalformedLines: parsed.hasMalformedLines)
                        summaryCache[cacheKey] = summary
                    }
                    if var session = summary.session {
                        let identity = ArchiveIdentity(sessionID: session.id, projectPath: session.projectPath)
                        session.isArchived = archivedSessions.contains(identity)
                        sessions.append(session)
                    }
                    if summary.hasMalformedLines { warnings.append("部分 Claude Code 会话记录包含无法读取的行，已跳过。") }
                } catch {
                    warnings.append("部分 Claude Code 会话文件无法读取，已跳过。")
                }
            }
        }

        // Drop entries for files that no longer exist. This bounds memory use
        // after a user deletes or moves a large number of sessions and avoids
        // retaining summaries for paths outside the current transcript tree.
        summaryCache = summaryCache.filter { discoveredKeys.contains($0.key) }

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
        let transcriptURLs = Self.transcriptURLs(for: session, in: configDirectory)
        guard transcriptURLs.count == 1, let fileURL = transcriptURLs.first else {
            if transcriptURLs.count > 1 {
                throw AgentSessionFailure(message: "找到多个匹配的 Claude Code 会话文件，无法唯一确定对话记录。")
            }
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

    public func archiveSession(_ session: SessionRecord) async throws {
        let fileURL = try validatedTranscriptURL(for: session)
        let summary = try Self.summarize(fileURL)
        guard let actualSession = summary.session else {
            throw AgentSessionFailure(message: "无法确认 Claude Code 会话所属的项目，未执行归档。")
        }

        var metadata = try readArchiveMetadata()
        let identity = ArchiveIdentity(sessionID: actualSession.id, projectPath: actualSession.projectPath)
        metadata.archivedSessions.insert(identity)
        try writeArchiveMetadata(metadata)
    }

    public func unarchiveSession(_ session: SessionRecord) async throws {
        let fileURL = try validatedTranscriptURL(for: session)
        let summary = try Self.summarize(fileURL)
        guard let actualSession = summary.session else {
            throw AgentSessionFailure(message: "无法确认 Claude Code 会话所属的项目，未执行取消归档。")
        }

        var metadata = try readArchiveMetadata()
        let identity = ArchiveIdentity(sessionID: actualSession.id, projectPath: actualSession.projectPath)
        metadata.archivedSessions.remove(identity)
        try writeArchiveMetadata(metadata)
    }

    public func deleteSession(_ session: SessionRecord) async throws {
        try await deleteSession(session, includingUnknownSidecarContents: false)
    }

    public func forceDeleteSession(_ session: SessionRecord) async throws {
        try await deleteSession(session, includingUnknownSidecarContents: true)
    }

    private func deleteSession(_ session: SessionRecord, includingUnknownSidecarContents: Bool) async throws {
        try Task.checkCancellation()
        let transcriptURL: URL
        let sidecarDirectory: URL?
        var metadata: ArchiveMetadata

        do {
            transcriptURL = try validatedTranscriptURL(for: session)
            sidecarDirectory = try validatedSidecarDirectory(
                for: transcriptURL,
                sessionID: session.id,
                includingUnknownContents: includingUnknownSidecarContents)

            let assets = (sidecarDirectory.map { [$0] } ?? []) + [transcriptURL]
            for asset in assets {
                if asset == transcriptURL {
                    try Self.validateRegularNonSymlinkFile(asset)
                } else {
                    try Self.validateDirectory(asset)
                }
            }
            metadata = try readArchiveMetadata()
        } catch let failure as AgentSessionFailure {
            throw failure
        } catch let failure as DeletionError {
            throw failure
        } catch {
            throw AgentSessionFailure(
                message: "Claude Code 删除预检失败，未执行任何删除：\(error.localizedDescription)")
        }

        metadata.archivedSessions.remove(
            ArchiveIdentity(sessionID: session.id, projectPath: session.projectPath))
        try Task.checkCancellation()

        // Recycle only the exact assets that were all inspected before the first mutation.
        let assets = (sidecarDirectory.map { [$0] } ?? []) + [transcriptURL]
        var trashedCount = 0

        for asset in assets {
            do {
                try trashItem(asset)
                trashedCount += 1
            } catch {
                // Trash may have completed the move before reporting an
                // error. Force the next refresh to inspect the disk again.
                summaryCache.removeValue(forKey: Self.cacheKey(for: transcriptURL))
                let description: String
                if asset == transcriptURL {
                    description = "Claude Code 主会话文件移入废纸篓失败"
                } else {
                    description = "Claude Code 子代理目录移入废纸篓失败"
                }
                throw ClaudeCodePartialMutationError(
                    message:
                        "\(description)：\(error.localizedDescription)。当前项目的移入结果可能未知；此前已确认移入 \(trashedCount) 项会话数据。请刷新会话列表后确认状态。"
                )
            }
        }

        // The transcript is gone even if persisting archive metadata fails;
        // invalidate it before attempting that second write so a recreated
        // file cannot accidentally reuse a stale summary.
        summaryCache.removeValue(forKey: Self.cacheKey(for: transcriptURL))

        do {
            try writeArchiveMetadata(metadata)
        } catch {
            throw ClaudeCodePartialMutationError(
                message: "会话文件已移入废纸篓，但清理 SessioX 归档状态失败：\(error.localizedDescription)")
        }
    }

    private struct ArchiveIdentity: Codable, Hashable, Sendable {
        let sessionID: String
        let projectPath: String

        init(sessionID: String, projectPath: String) {
            self.sessionID = sessionID
            self.projectPath = ProjectPath.canonical(projectPath)
        }
    }

    private struct ArchiveMetadata: Codable, Sendable {
        var version: Int
        var archivedSessions: Set<ArchiveIdentity>

        static let empty = Self(version: 1, archivedSessions: [])
    }

    private struct ClaudeCodePartialMutationError: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    public enum DeletionError: LocalizedError, Equatable, Sendable {
        case unknownSidecarContents

        public var errorDescription: String? {
            switch self {
            case .unknownSidecarContents:
                return "Claude Code 会话侧链目录包含未识别的数据，需要单独确认后才能一并移入废纸篓。"
            }
        }
    }

    private func readArchiveMetadata() throws -> ArchiveMetadata {
        guard FileManager.default.fileExists(atPath: archiveMetadataURL.path) else { return .empty }
        do {
            let data = try Data(contentsOf: archiveMetadataURL)
            let metadata = try JSONDecoder().decode(ArchiveMetadata.self, from: data)
            guard metadata.version == 1 else {
                throw AgentSessionFailure(message: "Claude Code 归档数据版本不受支持。")
            }
            return metadata
        } catch let failure as AgentSessionFailure {
            throw failure
        } catch {
            throw AgentSessionFailure(message: "Claude Code 归档数据无法读取：\(error.localizedDescription)")
        }
    }

    private func writeArchiveMetadata(_ metadata: ArchiveMetadata) throws {
        do {
            let parentDirectory = archiveMetadataURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(metadata).write(to: archiveMetadataURL, options: .atomic)
        } catch {
            throw AgentSessionFailure(message: "Claude Code 归档数据保存失败：\(error.localizedDescription)")
        }
    }

    private func validatedTranscriptURL(for session: SessionRecord) throws -> URL {
        guard session.agentID == .claudeCode else {
            throw AgentSessionFailure(message: "该会话不属于 Claude Code。")
        }
        guard Self.isSafeSessionID(session.id) else {
            throw AgentSessionFailure(message: "Claude Code 会话 ID 格式无效。")
        }
        try Self.validateDirectory(configDirectory.appendingPathComponent("projects", isDirectory: true))
        let matchingTranscripts = Self.transcriptURLs(for: session, in: configDirectory)
        guard matchingTranscripts.count == 1, let transcriptURL = matchingTranscripts.first else {
            if matchingTranscripts.count > 1 {
                throw AgentSessionFailure(message: "找到多个匹配的 Claude Code 会话文件，路径不唯一，未执行操作。")
            }
            throw AgentSessionFailure(message: "找不到与所选项目匹配的 Claude Code 本机会话文件。")
        }
        try Self.validateRegularNonSymlinkFile(transcriptURL)
        guard let summary = try? Self.summarize(transcriptURL),
            summary.session?.projectPath == ProjectPath.canonical(session.projectPath)
        else {
            throw AgentSessionFailure(message: "Claude Code 会话文件与所选项目不匹配，未执行操作。")
        }
        return transcriptURL
    }

    private func validatedSidecarDirectory(
        for transcriptURL: URL,
        sessionID: String,
        includingUnknownContents: Bool = false
    ) throws -> URL? {
        let bucketURL = transcriptURL.deletingLastPathComponent()
        let sessionDirectory = bucketURL.appendingPathComponent(sessionID, isDirectory: true)
        guard FileManager.default.fileExists(atPath: sessionDirectory.path) else { return nil }
        try Self.validateDirectory(sessionDirectory)

        guard sessionDirectory.deletingLastPathComponent().standardizedFileURL == bucketURL.standardizedFileURL,
            sessionDirectory.lastPathComponent == sessionID
        else {
            throw AgentSessionFailure(message: "Claude Code 会话侧链目录不在所选会话目录中，未执行操作。")
        }

        if includingUnknownContents {
            try Self.validateTrashableDirectoryTree(at: sessionDirectory, root: sessionDirectory)
            return sessionDirectory
        }

        let sessionContents: [URL]
        do {
            sessionContents = try FileManager.default.contentsOfDirectory(
                at: sessionDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
        } catch {
            throw AgentSessionFailure(message: "无法检查 Claude Code 会话侧链目录：\(error.localizedDescription)")
        }
        if sessionContents.isEmpty { return nil }
        guard sessionContents.count == 1, sessionContents[0].lastPathComponent == "subagents" else {
            try Self.validateTrashableDirectoryTree(at: sessionDirectory, root: sessionDirectory)
            throw DeletionError.unknownSidecarContents
        }

        let subagentsDirectory = sessionDirectory.appendingPathComponent("subagents", isDirectory: true)
        try Self.validateDirectory(subagentsDirectory)
        do {
            let sidecars = try FileManager.default.contentsOfDirectory(
                at: subagentsDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [])
            for sidecar in sidecars {
                let values = try sidecar.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else {
                    throw AgentSessionFailure(message: "Claude Code 子代理目录包含符号链接，未执行操作。")
                }
                guard sidecar.lastPathComponent.hasPrefix("agent-"),
                    sidecar.lastPathComponent.count > "agent-".count + ".jsonl".count,
                    sidecar.pathExtension == "jsonl",
                    values.isRegularFile == true
                else {
                    try Self.validateTrashableDirectoryTree(at: sessionDirectory, root: sessionDirectory)
                    throw DeletionError.unknownSidecarContents
                }
            }
            return sessionDirectory
        } catch let failure as AgentSessionFailure {
            throw failure
        } catch let failure as DeletionError {
            throw failure
        } catch {
            throw AgentSessionFailure(message: "无法检查 Claude Code 子代理记录：\(error.localizedDescription)")
        }
    }

    private static func validateTrashableDirectoryTree(at directory: URL, root: URL) throws {
        try validateTrashableItemType(directory)
        let rootPath = root.standardizedFileURL.path
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [])
        } catch {
            throw AgentSessionFailure(message: "无法检查 Claude Code 会话侧链目录：\(error.localizedDescription)")
        }

        for entry in entries {
            let standardizedEntry = entry.standardizedFileURL
            guard standardizedEntry.deletingLastPathComponent() == directory.standardizedFileURL,
                standardizedEntry.path.hasPrefix(rootPath + "/")
            else {
                throw AgentSessionFailure(message: "Claude Code 会话侧链目录包含越界路径，未执行操作。")
            }
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else {
                throw AgentSessionFailure(message: "Claude Code 会话侧链目录包含符号链接，未执行操作。")
            }
            if values.isDirectory == true {
                try validateTrashableDirectoryTree(at: entry, root: root)
            } else if values.isRegularFile != true {
                throw AgentSessionFailure(message: "Claude Code 会话侧链目录包含无法安全移入废纸篓的内容，未执行操作。")
            }
        }
    }

    private static func validateTrashableItemType(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true,
            values.isDirectory == true || values.isRegularFile == true
        else {
            throw AgentSessionFailure(message: "Claude Code 会话侧链目录包含无法安全移入废纸篓的内容，未执行操作。")
        }
    }

    private static func isSafeSessionID(_ sessionID: String) -> Bool {
        guard !sessionID.isEmpty, sessionID != ".", sessionID != "..", !sessionID.hasPrefix("agent-") else {
            return false
        }
        return sessionID.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || scalar == "-" || scalar == "_"
        }
    }

    private static func validateRegularNonSymlinkFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw AgentSessionFailure(message: "Claude Code 会话文件不是安全的普通文件，未执行操作。")
        }
    }

    private static func validateDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw AgentSessionFailure(message: "Claude Code 会话目录不是安全的普通目录，未执行操作。")
        }
    }

    private static func standardized(_ url: URL) -> URL {
        let path = (url.path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    private static func cacheKey(for fileURL: URL) -> String {
        fileURL.standardizedFileURL.path
    }

    private static func fileFingerprint(for fileURL: URL) throws -> FileFingerprint {
        let values = try fileURL.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey])
        return FileFingerprint(
            path: cacheKey(for: fileURL),
            size: Int64(values.fileSize ?? -1),
            modificationDate: values.contentModificationDate,
            // Foundation exposes this as an opaque value. On macOS it is
            // normally Data; if a filesystem returns another type, the
            // size/date fingerprint remains the portable fallback.
            resourceIdentifier: values.fileResourceIdentifier as? Data)
    }

    private static func transcriptURLs(for session: SessionRecord, in configDirectory: URL) -> [URL] {
        guard isSafeSessionID(session.id) else { return [] }
        let projectsDirectory = configDirectory.appendingPathComponent("projects", isDirectory: true)
        guard
            let projectDirectories = try? FileManager.default.contentsOfDirectory(
                at: projectsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        else { return [] }

        var matches: [URL] = []
        for projectDirectory in projectDirectories {
            guard
                let directoryValues = try? projectDirectory.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true,
                let files = try? FileManager.default.contentsOfDirectory(
                    at: projectDirectory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles])
            else { continue }
            for file in files
            where file.pathExtension == "jsonl"
                && file.deletingPathExtension().lastPathComponent == session.id
            {
                guard let fileValues = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                    fileValues.isRegularFile == true, fileValues.isSymbolicLink != true,
                    let summary = try? summarize(file).session,
                    summary.projectPath == ProjectPath.canonical(session.projectPath)
                else { continue }
                matches.append(file)
            }
        }
        return matches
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
