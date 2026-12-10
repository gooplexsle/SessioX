import CodexSessionsCore
import Foundation

struct TranscriptCacheKey: Hashable, Sendable {
    let agentID: AgentID
    let sessionID: String
    let includeTools: Bool

    init(agentID: AgentID = .codex, sessionID: String, includeTools: Bool) {
        self.agentID = agentID
        self.sessionID = sessionID
        self.includeTools = includeTools
    }
}

struct CachedTranscript: Sendable {
    let updatedAt: Date
    let historyMode: String
    var transcript: Transcript
    var nextCursor: String?
    var seenCursors: Set<String>
    var legacyLimit: Int

    init(session: SessionRecord, page: TranscriptPage) {
        updatedAt = session.updatedAt
        historyMode = session.historyMode
        transcript = Transcript(
            messages: page.messages, hasEarlierMessages: page.nextCursor != nil, warnings: page.warnings)
        nextCursor = page.nextCursor
        seenCursors = Set(page.nextCursor.map { [$0] } ?? [])
        legacyLimit = 200
    }

    init(session: SessionRecord, transcript: Transcript, legacyLimit: Int = 200) {
        updatedAt = session.updatedAt
        historyMode = session.historyMode
        self.transcript = transcript
        nextCursor = nil
        seenCursors = []
        self.legacyLimit = legacyLimit
    }

    var byteCount: Int { transcript.messages.reduce(0) { $0 + $1.text.utf8.count } }
    var canLoadEarlier: Bool {
        transcript.hasEarlierMessages && transcript.messages.count < 10_000 && byteCount < 24 * 1024 * 1024
    }

    mutating func prepend(_ page: TranscriptPage) throws {
        if let cursor = page.nextCursor, !seenCursors.insert(cursor).inserted {
            throw AppServerFailure(message: L10n.string("Codex 返回了重复的消息分页游标，请刷新对话后重试。"))
        }
        var identifiers = Set(transcript.messages.map(\.id))
        let older = page.messages.filter { identifiers.insert($0.id).inserted }
        transcript.messages.insert(contentsOf: older, at: 0)
        transcript.hasEarlierMessages = page.nextCursor != nil
        for warning in page.warnings where !transcript.warnings.contains(warning) {
            transcript.warnings.append(warning)
        }
        nextCursor = page.nextCursor
    }
}

struct TranscriptCache {
    private struct Entry {
        let value: CachedTranscript
        let bytes: Int
    }

    private var entries: [TranscriptCacheKey: Entry] = [:]
    private var recency: [TranscriptCacheKey] = []
    private(set) var byteCount = 0
    let maximumEntries: Int
    let maximumBytes: Int

    init(maximumEntries: Int = 8, maximumBytes: Int = 24 * 1024 * 1024) {
        self.maximumEntries = maximumEntries
        self.maximumBytes = maximumBytes
    }

    mutating func value(for key: TranscriptCacheKey, session: SessionRecord) -> CachedTranscript? {
        guard let entry = entries[key] else { return nil }
        guard entry.value.updatedAt == session.updatedAt, entry.value.historyMode == session.historyMode else {
            remove(key)
            return nil
        }
        recency.removeAll { $0 == key }
        recency.append(key)
        return entry.value
    }

    mutating func insert(_ value: CachedTranscript, for key: TranscriptCacheKey) {
        remove(key)
        let bytes = value.byteCount
        guard maximumEntries > 0, bytes <= maximumBytes else { return }
        while let oldest = recency.first, entries.count >= maximumEntries || byteCount + bytes > maximumBytes {
            remove(oldest)
        }
        entries[key] = Entry(value: value, bytes: bytes)
        byteCount += bytes
        recency.append(key)
    }

    mutating func remove(_ key: TranscriptCacheKey) {
        if let entry = entries.removeValue(forKey: key) { byteCount -= entry.bytes }
        recency.removeAll { $0 == key }
    }

    mutating func removeAll() {
        entries.removeAll()
        recency.removeAll()
        byteCount = 0
    }
}
