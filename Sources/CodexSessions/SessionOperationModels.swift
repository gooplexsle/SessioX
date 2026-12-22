import CodexSessionsCore
import Foundation

struct SessionDeletionRequest: Identifiable {
    enum Source: Equatable {
        case listedSessions
        case inspectedAttachedThread(detailsID: UUID)
        case missingProject(path: String, agent: AgentID)
    }

    let id = UUID()
    let sessions: [ThreadMetadata]
    let connectionID: UUID
    let source: Source
    let isBatch: Bool
    let isArchivedBatch: Bool

    var session: ThreadMetadata { sessions[0] }
    var isAttachedThread: Bool {
        if case .inspectedAttachedThread = source { return true }
        return false
    }

    var missingProjectPath: String? {
        guard case .missingProject(let path, _) = source else { return nil }
        return path
    }

    var missingProjectAgent: AgentID? {
        guard case .missingProject(_, let agent) = source else { return nil }
        return agent
    }

    // Kept as a source-compatible alias for existing OpenCode project deletion callers.
    var missingOpenCodeProjectPath: String? { missingProjectPath }

    init(session: SessionRecord, connectionID: UUID) {
        self.init(sessions: [session], connectionID: connectionID, isBatch: false, isArchivedBatch: false)
    }

    init(
        sessions: [SessionRecord], connectionID: UUID, isBatch: Bool = false, isArchivedBatch: Bool = false
    ) {
        precondition(!sessions.isEmpty)
        self.sessions = sessions.map(ThreadMetadata.init(session:))
        self.connectionID = connectionID
        self.source = .listedSessions
        self.isBatch = isBatch
        self.isArchivedBatch = isArchivedBatch
    }

    init(sessions: [SessionRecord], connectionID: UUID, missingProjectPath: String, agent: AgentID) {
        precondition(!sessions.isEmpty)
        self.sessions = sessions.map(ThreadMetadata.init(session:))
        self.connectionID = connectionID
        self.source = .missingProject(path: ProjectPath.canonical(missingProjectPath), agent: agent)
        self.isBatch = false
        self.isArchivedBatch = false
    }

    init(attachedThread: ThreadMetadata, detailsID: UUID, connectionID: UUID) {
        self.sessions = [attachedThread]
        self.connectionID = connectionID
        self.source = .inspectedAttachedThread(detailsID: detailsID)
        self.isBatch = false
        self.isArchivedBatch = false
    }
}

enum SessionDeletionRecovery: Equatable {
    case deletedNeedsRefresh
    case outcomeUnknown

    var title: String {
        switch self {
        case .deletedNeedsRefresh: return L10n.string("会话已删除，列表待更新")
        case .outcomeUnknown: return L10n.string("删除结果尚未确认")
        }
    }
}

struct SessionDeletionBaseline {
    var sessionIDs: Set<String>
    var projectPaths: Set<String>
    var outcomeUnknown = false

    init(sessions: [SessionRecord]) {
        sessionIDs = Set(sessions.map(\.id))
        projectPaths = Set(sessions.map(\.projectPath))
    }

    mutating func merge(_ other: SessionDeletionBaseline) {
        sessionIDs.formUnion(other.sessionIDs)
        projectPaths.formUnion(other.projectPaths)
        outcomeUnknown = outcomeUnknown || other.outcomeUnknown
    }
}

struct SessionEventOverlay {
    var revision: Int
    var session: SessionRecord?
    var archived: Bool?
}

struct SessionDeletionProgress {
    let targetIDs: Set<String>
    var failures: [String: String] = [:]

    func summary(deletedIDs: Set<String>, uncertainID: String? = nil) -> String {
        guard targetIDs.count > 1 else { return "" }
        let confirmedIDs = targetIDs.intersection(deletedIDs)
        let remainingFailures = failures.filter { !confirmedIDs.contains($0.key) }
        let unknownCount = uncertainID.map { confirmedIDs.contains($0) ? 0 : 1 } ?? 0
        let unsentCount = max(0, targetIDs.count - confirmedIDs.count - remainingFailures.count - unknownCount)
        let details = remainingFailures.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n")
        let counts = L10n.string(
            "已确认删除 %ld 项，明确失败 %ld 项，结果未知 %ld 项，未发送 %ld 项。",
            confirmedIDs.count, remainingFailures.count, unknownCount, unsentCount)
        return details.isEmpty ? counts : counts + "\n" + details + "\n"
    }
}
