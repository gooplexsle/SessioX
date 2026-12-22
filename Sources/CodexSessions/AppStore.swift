import AppKit
import CodexSessionsCore
import Combine

enum SidebarSelection: Hashable {
    case scope(SessionScope)
    case project(String)
}

enum AppAppearance: String, CaseIterable, Identifiable, Hashable {
    case system, light, dark

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return L10n.string("跟随系统")
        case .light: return L10n.string("浅色")
        case .dark: return L10n.string("深色")
        }
    }
    var nativeAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

struct AttachedThreadDeletionDetails: Identifiable {
    let id = UUID()
    let connectionID: UUID
    let message: String
    let blockingThreadIDs: [String]
    var metadata: [String: ThreadMetadata] = [:]
    var metadataErrors: [String: String] = [:]
}

private struct AgentSessionSnapshotCacheKey: Hashable {
    let agent: AgentID
    let showSubagents: Bool
    let codexHomePath: String
    let codexExecutablePath: String
}

private struct CachedAgentSessionSnapshot {
    let sessions: [SessionRecord]
    let warnings: [String]
    let lastRefreshed: Date?
    var requiresRefresh: Bool

    func isFresh(at date: Date, ttl: TimeInterval) -> Bool {
        guard !requiresRefresh, let lastRefreshed else { return false }
        let age = date.timeIntervalSince(lastRefreshed)
        return age >= 0 && age < ttl
    }
}

enum ClaudeCodeDiagnosticRecorder {
    static func make(log: DiagnosticLog?) -> @Sendable (String, [String: String]) -> Void {
        { event, fields in
            guard let log else { return }
            let safeEvent =
                event.range(
                    of: "^[A-Za-z][A-Za-z0-9_.-]{0,79}$", options: .regularExpression) != nil ? event : "event"
            var sanitizedFields: [String: String] = [:]
            for (key, value) in fields {
                let normalizedKey = key.lowercased().filter { $0.isLetter || $0.isNumber }
                if let tokenKey = tokenFieldName(for: normalizedKey) {
                    sanitizedFields[tokenKey] = log.projectToken(for: value)
                } else if safeStringFieldNames.contains(normalizedKey),
                    value.range(of: "^[A-Za-z0-9_.-]{1,100}$", options: .regularExpression) != nil
                {
                    sanitizedFields[key] = value
                } else if booleanFieldNames.contains(normalizedKey), value == "true" || value == "false" {
                    sanitizedFields[key] = value
                } else if isNumericField(normalizedKey), Int(value) != nil {
                    sanitizedFields[key] = value
                }
            }
            log.record("claude.provider.\(safeEvent)", fields: sanitizedFields)
        }
    }

    private static let safeStringFieldNames: Set<String> = [
        "mode", "stage", "outcome", "assettype", "itemkind", "reason", "errordomain", "agentid", "failurekind",
        "errorcode",
    ]
    private static let booleanFieldNames: Set<String> = ["recognized", "forced", "isbatch", "isarchivedbatch"]

    private static func isNumericField(_ key: String) -> Bool {
        key == "index" || key == "depth" || key.hasSuffix("count") || key.hasSuffix("index")
    }

    private static func tokenFieldName(for key: String) -> String? {
        switch key {
        case "sessionid", "sessionidentifier", "targetid": return "session_id_token"
        case "projectpath", "projectdirectory": return "project_token"
        case "transcriptpath", "transcriptfile": return "transcript_path_token"
        case "sidecarpath", "sidecardirectory": return "sidecar_path_token"
        case "assetpath", "assetfile": return "asset_path_token"
        case "entrypath", "entryfile", "filename": return "entry_path_token"
        case "file", "filepath", "path", "url": return "path_token"
        case "directory", "directorypath": return "directory_path_token"
        default: return nil
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var selectedAgent: AgentID = .codex
    @Published var sessions: [SessionRecord] = [] {
        didSet { reconcileBatchSelection() }
    }
    @Published var preferences = AppPreferences() {
        didSet { reconcileBatchSelection() }
    }
    @Published var navigation: SidebarSelection = .scope(.all) {
        didSet {
            if oldValue != navigation {
                isBatchSelecting = false
                batchSelectedSessionIDs = []
                showArchivedInProject = false
            }
        }
    }
    @Published var selectedSessionID: String? {
        didSet {
            if oldValue != selectedSessionID {
                cancelTranscriptRequest()
                if isMutatingSession {
                    clearDisplayedTranscript()
                    isLoadingTranscript = selectedSessionID != nil
                }
            }
        }
    }
    @Published var search = "" {
        didSet { reconcileBatchSelection() }
    }
    @Published var sort: SessionSort = .updated
    @Published var showArchivedInProject = false {
        didSet {
            reconcileBatchSelection()
            if oldValue != showArchivedInProject { reconcileSelection() }
        }
    }
    @Published var includeTools = false {
        didSet { if oldValue != includeTools { cancelTranscriptRequest() } }
    }
    @Published var transcript = Transcript(messages: [])
    @Published var isLoading = false
    @Published var isLoadingTranscript = false
    @Published var isLaunching = false
    @Published private(set) var pendingSessionDeletion: SessionDeletionRequest?
    @Published private(set) var pendingClaudeForceDeletion: SessionDeletionRequest?
    @Published private(set) var deletingSessionID: String?
    @Published private(set) var isRefreshingAfterDeletion = false
    @Published private(set) var sessionDeletionRecovery: SessionDeletionRecovery?
    @Published private(set) var attachedThreadDeletionDetails: AttachedThreadDeletionDetails?
    @Published private(set) var isAttachedThreadDetailsPresented = false
    @Published private(set) var isLoadingAttachedThreadMetadata = false
    @Published private(set) var archivingSessionID: String?
    @Published private(set) var isRestoringSession = false
    @Published private(set) var isBatchArchiving = false
    @Published private(set) var isBatchSelecting = false
    @Published private(set) var batchSelectedSessionIDs: Set<String> = []
    @Published private(set) var deletionProgressText: String?
    @Published var errorMessage: String? {
        didSet {
            sessionDeletionRecovery = nil
            if errorMessage != nil { clearAttachedThreadDetails() }
        }
    }
    @Published var warnings: [String] = []
    @Published var lastRefreshed: Date?
    @Published var toast: String?
    @Published private(set) var canLoadEarlierMessages = false
    @Published private(set) var refreshRevision = 0
    @Published private(set) var isExportingDiagnostics = false
    let isDemo: Bool
    let diagnosticLog: DiagnosticLog?
    private var repository: SessionRepository?
    private var client: AppServerClient?
    private var notificationTask: Task<Void, Never>?
    private var connectionID = UUID()
    private var refreshRequest = UUID()
    private var deletionRequest = UUID()
    private var archiveRequest = UUID()
    private var batchArchiveRequest: UUID?
    private var deletedSessionIDs: Set<String> = []
    private var sessionEventRevision = 0
    private var sessionEventOverlays: [String: SessionEventOverlay] = [:]
    private var sessionSnapshotCache: [AgentSessionSnapshotCacheKey: CachedAgentSessionSnapshot] = [:]
    private var activeSessionSnapshotKey: AgentSessionSnapshotCacheKey?
    private static let sessionSnapshotCacheTTL: TimeInterval = 30
    private var deletionRecoveryBaseline: SessionDeletionBaseline?
    private var activeDeletionBaseline: SessionDeletionBaseline?
    private var activeDeletionProgress: SessionDeletionProgress?
    private var deletionAwaitingReply = false
    private var archiveAwaitingReply = false
    private var attachedThreadMetadataRequest = UUID()
    private var attachedThreadMetadataTask: Task<ThreadMetadata, Error>?
    private var queuedAttachedThreadDeletion: SessionDeletionRequest?
    private let preferencesFile: PreferencesFile
    private var transcriptRequest = UUID()
    private var transcriptTask: Task<CachedTranscript, Error>?
    private var transcriptCache = TranscriptCache()
    private var displayedTranscriptKey: TranscriptCacheKey?
    private var currentTranscript: CachedTranscript?
    private var toastTask: Task<Void, Never>?
    private let diagnostics: AppDiagnostics
    private let terminalLauncher: TerminalLauncher
    private let agentProviderRegistry: AgentProviderRegistry?
    private var activeSessionLoadTask: Task<SessionSnapshot, Error>?

    init(
        repository: SessionRepository? = nil, preferencesURL: URL? = nil, demo: Bool? = nil,
        diagnosticLog: DiagnosticLog? = nil, agentProviderRegistry: AgentProviderRegistry? = nil
    ) {
        let demoMode = demo ?? ProcessInfo.processInfo.arguments.contains("--demo")
        isDemo = demoMode
        self.diagnosticLog = demoMode ? nil : diagnosticLog
        diagnostics = AppDiagnostics(log: demoMode ? nil : diagnosticLog)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodexSessions", isDirectory: true)
        let preferencesLocation = preferencesURL ?? support.appendingPathComponent("preferences.json")
        preferencesFile = PreferencesFile(url: preferencesLocation)
        terminalLauncher = TerminalLauncher(preferencesURL: preferencesLocation)
        self.repository = repository
        let effectiveDiagnosticLog = demoMode ? nil : diagnosticLog
        self.agentProviderRegistry =
            agentProviderRegistry
            ?? (try? AgentProviderRegistry(
                providers: [
                    ClaudeCodeSessionProvider(
                        diagnosticRecorder: ClaudeCodeDiagnosticRecorder.make(log: effectiveDiagnosticLog)),
                    OpenCodeSessionProvider(),
                ]))
        var startupError: Error?
        var startupErrorFields: [String: String]?
        if !isDemo {
            do { preferences = try preferencesFile.load() } catch {
                startupError = error
                startupErrorFields = AppDiagnostics.errorFields(error)
            }
        }
        L10n.setLanguage(preferences.language)
        selectedAgent = preferences.selectedAgent
        preferences.appearance = (AppAppearance(rawValue: preferences.appearance) ?? .system).rawValue
        if let project = preferences.selectedProject {
            navigation = .project(project)
        } else {
            navigation = .scope(SessionScope(rawValue: preferences.scope) ?? .all)
        }
        selectedSessionID = preferences.selectedSessionID(for: selectedAgent)
        errorMessage = startupError.map {
            L10n.string("应用偏好无法读取，已使用默认设置。原文件保持不变。%@", $0.localizedDescription)
        }
        diagnostics.recordStartup(appearance: appearance.rawValue)
        if let startupErrorFields {
            self.diagnosticLog?.record("preferences.load_failure", fields: startupErrorFields)
        }
    }

    var codexHome: URL {
        let defaultHome =
            ProcessInfo.processInfo.environment["CODEX_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        return URL(fileURLWithPath: preferences.codexHomePath.isEmpty ? defaultHome : preferences.codexHomePath)
    }

    var selectedProject: String? {
        if case .project(let path) = navigation { return path }
        return nil
    }

    var scope: SessionScope {
        if case .scope(let scope) = navigation { return scope }
        return showArchivedInProject ? .archived : .all
    }

    var visibleSessions: [SessionRecord] {
        SessionQuery.filter(
            agentSessions, project: selectedProject, scope: scope, search: search,
            favorites: preferences.favoriteSessionIDs(for: selectedAgent),
            showSubagents: preferences.showSubagents, sort: sort)
    }

    var agentSessions: [SessionRecord] { sessions.filter { $0.agentID == selectedAgent } }

    var selectedAgentCapabilities: AgentCapabilities {
        if selectedAgent == .codex {
            return [.readSessions, .viewTranscript, .resume, .archive, .delete, .toolMessages, .createSession]
        }
        return agentProviderRegistry?.provider(for: selectedAgent)?.descriptor.capabilities ?? []
    }

    var projects: [ProjectRecord] {
        SessionQuery.projects(
            sessions: agentSessions, favorites: preferences.favoriteProjectPaths(for: selectedAgent),
            showSubagents: preferences.showSubagents,
            knownProjects: selectedAgent == .codex ? preferences.knownProjects : []
        )
        .filter { !isProjectRemoved($0.path) }
    }

    var selectedSession: SessionRecord? {
        agentSessions.first { $0.id == selectedSessionID }
    }
    var isDeletingSession: Bool { deletingSessionID != nil }
    var isDeletionInteractionLocked: Bool { isDeletingSession || isRefreshingAfterDeletion }
    var isMutatingSession: Bool {
        isDeletingSession || archivingSessionID != nil || isRefreshingAfterDeletion || isBatchArchiving
    }
    var canDeleteSession: Bool {
        selectedAgentCapabilities.contains(.delete) && !isMutatingSession
            && !isLoading && !isLaunching
    }
    var canArchiveSession: Bool {
        selectedAgentCapabilities.contains(.archive) && !isMutatingSession
            && !isLoading && !isLaunching
    }
    var canAddProject: Bool {
        selectedAgent == .codex && selectedAgentCapabilities.contains(.createSession)
            && !isLoading && !isMutatingSession
    }
    var supportsBatchSelection: Bool {
        selectedAgent == .codex ? selectedProject != nil || scope == .archived : true
    }
    var canBatchSelect: Bool {
        supportsBatchSelection
            && !isMutatingSession && !isLoading && !isLaunching
            && !selectedAgentCapabilities.intersection([.delete, .archive]).isEmpty
    }
    var canBatchDelete: Bool { canBatchSelect && canDeleteSession }
    var canBatchArchive: Bool {
        canBatchSelect && selectedAgentCapabilities.contains(.archive)
            && !batchSelectedSessionIDs.isEmpty
            && visibleSessions.contains { batchSelectedSessionIDs.contains($0.id) && $0.agentID == selectedAgent }
    }
    var pageTitle: String { selectedProject.map { URL(fileURLWithPath: $0).lastPathComponent } ?? scope.title }
    var activeSessionCount: Int {
        agentSessions.filter { !$0.isArchived && (preferences.showSubagents || !$0.isSubagent) }.count
    }
    var appearance: AppAppearance { AppAppearance(rawValue: preferences.appearance) ?? .system }
    var language: AppLanguage { preferences.language }
    var canExportDiagnostics: Bool {
        diagnosticLog != nil && !isDeletionInteractionLocked && !isExportingDiagnostics
    }

    func setAppearance(_ appearance: AppAppearance) {
        guard !isDeletionInteractionLocked, preferences.appearance != appearance.rawValue else { return }
        preferences.appearance = appearance.rawValue
        diagnosticLog?.record("appearance.changed", fields: ["preference": appearance.rawValue])
        savePreferences()
    }

    func setLanguage(_ language: AppLanguage) {
        guard !isDeletionInteractionLocked, preferences.language != language else { return }
        L10n.setLanguage(language)
        preferences.language = language
        savePreferences()
    }

    func selectAgent(_ agent: AgentID) {
        guard agent != selectedAgent, !isDeletingSession, archivingSessionID == nil,
            !isBatchArchiving,
            !isRefreshingAfterDeletion
        else { return }

        let searchWasNonempty = !search.isEmpty
        if let activeSessionSnapshotKey {
            cacheActiveSessionSnapshot(for: activeSessionSnapshotKey)
        }
        preferences.setSelectedSessionID(selectedSessionID, for: selectedAgent)
        activeSessionLoadTask?.cancel()
        activeSessionLoadTask = nil
        refreshRequest = UUID()
        cancelTranscriptRequest()
        transcriptCache.removeAll()
        clearDisplayedTranscript()
        sessions = []
        warnings = []
        errorMessage = nil
        lastRefreshed = nil
        isLoading = false
        isLoadingTranscript = false
        pendingSessionDeletion = nil
        pendingClaudeForceDeletion = nil
        deletionRecoveryBaseline = nil
        activeDeletionBaseline = nil
        activeDeletionProgress = nil
        sessionDeletionRecovery = nil
        clearAttachedThreadDetails()
        isBatchSelecting = false
        batchSelectedSessionIDs = []
        deletionProgressText = nil
        deletedSessionIDs = []
        sessionEventOverlays = [:]
        sessionEventRevision = 0
        activeSessionSnapshotKey = nil
        showArchivedInProject = false
        // Invalidate confirmations and notification callbacks captured for the previous agent.
        connectionID = UUID()
        notificationTask?.cancel()
        notificationTask = nil
        if client != nil {
            let previousClient = client
            client = nil
            repository = nil
            Task { await previousClient?.disconnect() }
        }
        navigation = .scope(.all)
        search = ""
        preferences.selectedProject = nil
        preferences.scope = SessionScope.all.rawValue
        preferences.selectedAgent = agent
        selectedAgent = agent
        let snapshotKey = sessionSnapshotCacheKey(agent: agent, showSubagents: preferences.showSubagents)
        let cachedSnapshot = sessionSnapshotCache[snapshotKey]
        let cacheWasFresh = cachedSnapshot?.isFresh(at: Date(), ttl: Self.sessionSnapshotCacheTTL) ?? false
        restoreSessionSnapshot(for: snapshotKey)
        selectedSessionID = preferences.selectedSessionID(for: agent)
        if activeSessionSnapshotKey != nil {
            reconcileSelection()
            preferences.setSelectedSessionID(selectedSessionID, for: agent)
        }
        diagnosticLog?.record(
            "session.cache.restore",
            fields: [
                "agent_id": agent.rawValue,
                "restored_count": String(sessions.filter { $0.agentID == agent }.count),
                "cache_fresh": String(cacheWasFresh),
                "search_was_nonempty": String(searchWasNonempty),
            ])
        if !selectedAgentCapabilities.contains(.toolMessages) { includeTools = false }
        savePreferences()
        refreshRevision += 1
        Task { await refresh(force: false) }
    }

    func count(for scope: SessionScope) -> Int {
        SessionQuery.count(
            agentSessions, project: nil, scope: scope, search: "",
            favorites: preferences.favoriteSessionIDs(for: selectedAgent),
            showSubagents: preferences.showSubagents)
    }

    func refresh(force: Bool = true) async {
        guard !isLoading, !isMutatingSession else { return }
        if deletionRecoveryBaseline != nil {
            await refreshAfterSessionDeletion()
            return
        }
        let agent = selectedAgent
        let showSubagents = preferences.showSubagents
        let snapshotKey = sessionSnapshotCacheKey(agent: agent, showSubagents: showSubagents)
        if !force, let cached = sessionSnapshotCache[snapshotKey],
            cached.isFresh(at: Date(), ttl: Self.sessionSnapshotCacheTTL)
        {
            return
        }
        let priorCodexSnapshot: SessionSnapshot? = {
            guard agent == .codex, activeSessionSnapshotKey == snapshotKey else { return nil }
            let priorSessions = sessions.filter { $0.agentID == .codex }
            guard !priorSessions.isEmpty else { return nil }
            return SessionSnapshot(sessions: priorSessions, warnings: warnings, source: "cached")
        }()
        let priorCodexRefreshedAt = priorCodexSnapshot == nil ? nil : lastRefreshed
        let request = UUID()
        refreshRequest = request
        isLoading = true
        diagnostics.recordRefreshStarted(reason: "launch_or_manual", showSubagents: preferences.showSubagents)
        defer {
            if refreshRequest == request {
                isLoading = false
                activeSessionLoadTask = nil
            }
        }
        var sourceConnection: UUID?
        var codexReturnedNoSessions = false
        var retainedPriorCodexSnapshot = false
        do {
            if isDemo {
                let demoSessions = agent == .codex ? DemoData.sessions : []
                guard refreshRequest == request, selectedAgent == agent, !Task.isCancelled else { return }
                sessions = demoSessions
            } else {
                let eventRevision: Int
                let task: Task<SessionSnapshot, Error>
                if agent == .codex {
                    let repository = try connectedRepository()
                    sourceConnection = connectionID
                    eventRevision = sessionEventRevision
                    task = Task { try await repository.loadSessions(showSubagents: showSubagents) }
                } else if let provider = agentProviderRegistry?.provider(for: agent) {
                    sourceConnection = connectionID
                    eventRevision = sessionEventRevision
                    task = Task { try await provider.loadSessions(showSubagents: showSubagents) }
                } else {
                    throw AgentSessionFailure(message: L10n.string("%@ 会话服务当前不可用。", agent.displayName))
                }
                activeSessionLoadTask = task
                let snapshot = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                if agent == .codex, let sourceConnection {
                    recordThreadListResult(snapshot, connection: sourceConnection)
                }
                guard refreshRequest == request, let sourceConnection,
                    connectionID == sourceConnection,
                    selectedAgent == agent, !Task.isCancelled
                else { return }
                if agent == .codex {
                    let codexSnapshot = SessionSnapshot(
                        sessions: snapshot.sessions.filter { $0.agentID == .codex },
                        warnings: snapshot.warnings, source: snapshot.source)
                    codexReturnedNoSessions = codexSnapshot.sessions.isEmpty
                    if !force, codexSnapshot.sessions.isEmpty, let priorCodexSnapshot {
                        let retainedSnapshot = SessionSnapshot(
                            sessions: priorCodexSnapshot.sessions,
                            warnings: priorCodexSnapshot.warnings,
                            source: priorCodexSnapshot.source)
                        sessions = mergedSessions(from: retainedSnapshot, since: eventRevision)
                        var retainedWarnings = priorCodexSnapshot.warnings
                        for warning in snapshot.warnings {
                            if !retainedWarnings.contains(warning) { retainedWarnings.append(warning) }
                        }
                        let emptyRefreshWarning: String
                        if preferences.language.locale.identifier.lowercased().hasPrefix("zh") {
                            emptyRefreshWarning = "Codex 自动刷新返回空列表，暂时保留上次会话。请手动刷新确认。"
                        } else {
                            emptyRefreshWarning =
                                "Codex returned an empty list during automatic refresh. The last known sessions remain visible; refresh manually to confirm."
                        }
                        if !retainedWarnings.contains(emptyRefreshWarning) {
                            retainedWarnings.append(emptyRefreshWarning)
                        }
                        warnings = retainedWarnings
                        lastRefreshed = priorCodexRefreshedAt
                        retainedPriorCodexSnapshot = true
                        diagnosticLog?.record(
                            "session.refresh.empty_retained",
                            fields: [
                                "agent_id": AgentID.codex.rawValue,
                                "retained_count": String(sessions.count),
                            ])
                    } else {
                        sessions = mergedSessions(from: codexSnapshot, since: eventRevision)
                        warnings = snapshot.warnings
                    }
                    rememberProjects(from: sessions)
                } else {
                    sessions = snapshot.sessions.filter { $0.agentID == agent }
                    warnings = snapshot.warnings
                }
            }
            if !retainedPriorCodexSnapshot { lastRefreshed = Date() }
            activeSessionSnapshotKey = snapshotKey
            reconcileSelection()
            cancelTranscriptRequest()
            transcriptCache.removeAll()
            refreshRevision += 1
            recordSessionDiagnostics(reason: "launch_or_manual")
            cacheActiveSessionSnapshot(
                for: snapshotKey, requiresRefresh: codexReturnedNoSessions, refreshedAt: lastRefreshed)
        } catch is CancellationError {
            diagnosticLog?.record("session.refresh.cancelled", fields: ["reason": "launch_or_manual"])
        } catch {
            diagnostics.recordRefreshFailure(error, reason: "launch_or_manual")
            guard refreshRequest == request, selectedAgent == agent else { return }
            if let sourceConnection, connectionID != sourceConnection { return }
            markSessionSnapshotStale(for: snapshotKey)
            errorMessage = error.localizedDescription
            if activeSessionSnapshotKey == snapshotKey {
                cacheActiveSessionSnapshot(for: snapshotKey, requiresRefresh: true)
            }
        }
    }

    private func sessionSnapshotCacheKey(agent: AgentID, showSubagents: Bool) -> AgentSessionSnapshotCacheKey {
        guard agent == .codex else {
            return AgentSessionSnapshotCacheKey(
                agent: agent, showSubagents: showSubagents, codexHomePath: "", codexExecutablePath: "")
        }
        return AgentSessionSnapshotCacheKey(
            agent: agent,
            showSubagents: showSubagents,
            codexHomePath: codexHome.standardizedFileURL.path,
            codexExecutablePath: preferences.codexExecutablePath.isEmpty
                ? (resolvedExecutable() ?? "") : preferences.codexExecutablePath)
    }

    private func cacheActiveSessionSnapshot(
        for key: AgentSessionSnapshotCacheKey, requiresRefresh: Bool? = nil, refreshedAt: Date? = nil
    ) {
        let existing = sessionSnapshotCache[key]
        let snapshotDate =
            refreshedAt ?? existing?.lastRefreshed
            ?? (activeSessionSnapshotKey == key ? lastRefreshed : nil)
        sessionSnapshotCache[key] = CachedAgentSessionSnapshot(
            sessions: sessions.filter { $0.agentID == key.agent },
            warnings: warnings,
            lastRefreshed: snapshotDate,
            requiresRefresh: requiresRefresh ?? existing?.requiresRefresh ?? false)
    }

    private func restoreSessionSnapshot(for key: AgentSessionSnapshotCacheKey) {
        guard let cached = sessionSnapshotCache[key] else {
            activeSessionSnapshotKey = nil
            return
        }
        activeSessionSnapshotKey = key
        sessions = cached.sessions
        warnings = cached.warnings
        lastRefreshed = cached.lastRefreshed
        reconcileSelection()
    }

    private func markSessionSnapshotStale(for key: AgentSessionSnapshotCacheKey) {
        if activeSessionSnapshotKey == key {
            cacheActiveSessionSnapshot(for: key, requiresRefresh: true)
            return
        }
        guard var cached = sessionSnapshotCache[key] else { return }
        cached.requiresRefresh = true
        sessionSnapshotCache[key] = cached
    }

    private func syncActiveSessionSnapshot(requiresRefresh: Bool = true) {
        let key = sessionSnapshotCacheKey(agent: selectedAgent, showSubagents: preferences.showSubagents)
        activeSessionSnapshotKey = key
        cacheActiveSessionSnapshot(for: key, requiresRefresh: requiresRefresh)
    }

    private func recordThreadListResult(_ snapshot: SessionSnapshot, connection: UUID) {
        guard connection == connectionID else { return }
        diagnostics.recordThreadListResult(snapshot, hasClient: client != nil)
    }

    private func recordSessionDiagnostics(reason: String) {
        guard diagnosticLog != nil else { return }
        let allProjects = SessionQuery.projects(
            sessions: sessions, favorites: preferences.favoriteProjects, showSubagents: preferences.showSubagents,
            knownProjects: preferences.knownProjects)
        diagnostics.recordSessions(
            reason: reason, agentID: selectedAgent, sessions: sessions, projects: allProjects,
            hiddenProjectPaths: Set(allProjects.filter { isProjectRemoved($0.path) }.map(\.path)),
            visibleSessionCount: visibleSessions.count)
    }

    func recordProjectLayout(project: ProjectRecord, rowSize: CGSize, textSize: CGSize, colorScheme: String) {
        diagnostics.recordProjectLayout(
            project: project, rowSize: rowSize, textSize: textSize, colorScheme: colorScheme)
    }

    func navigate(_ selection: SidebarSelection) {
        guard !isDeletionInteractionLocked else { return }
        navigation = selection
        search = ""
        reconcileSelection()
        persistSelection()
    }

    func reconcileSelection() {
        if let path = selectedProject, lastRefreshed != nil || !sessions.isEmpty,
            !projects.contains(where: { $0.path == path })
        {
            navigation = .scope(.all)
            preferences.selectedProject = nil
            preferences.scope = SessionScope.all.rawValue
        }
        let visible = visibleSessions
        if !visible.contains(where: { $0.id == selectedSessionID }) { selectedSessionID = visible.first?.id }
    }

    func persistSelection() {
        preferences.selectedProject = selectedProject
        preferences.scope = scope.rawValue
        preferences.setSelectedSessionID(selectedSessionID, for: selectedAgent)
        savePreferences()
    }

    func loadTranscript(forceRefresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        guard !isMutatingSession else {
            if displayedTranscriptKey?.sessionID != selectedSessionID { clearDisplayedTranscript() }
            isLoadingTranscript = selectedSession != nil && transcript.messages.isEmpty
            return
        }
        cancelTranscriptRequest()
        let request = UUID()
        transcriptRequest = request
        guard let session = selectedSession else {
            transcript = Transcript(messages: [])
            displayedTranscriptKey = nil
            currentTranscript = nil
            canLoadEarlierMessages = false
            return
        }
        let effectiveIncludeTools = includeTools && selectedAgentCapabilities.contains(.toolMessages)
        let key = TranscriptCacheKey(
            agentID: session.agentID, sessionID: session.id, includeTools: effectiveIncludeTools)
        if forceRefresh { transcriptCache.remove(key) }
        if !forceRefresh, let cached = transcriptCache.value(for: key, session: session) {
            displayTranscript(cached, key: key)
            return
        }
        if displayedTranscriptKey != key {
            transcript = Transcript(messages: [])
            currentTranscript = nil
            canLoadEarlierMessages = false
        }
        displayedTranscriptKey = key
        isLoadingTranscript = true
        defer {
            if transcriptRequest == request {
                isLoadingTranscript = false
                transcriptTask = nil
            }
        }
        do {
            if isDemo {
                displayTranscript(
                    CachedTranscript(
                        session: session, transcript: Transcript(messages: DemoData.messages(for: session))), key: key)
                return
            }
            let task: Task<CachedTranscript, Error>
            if session.agentID == .codex {
                let repository = try connectedRepository()
                task = Task { () throws -> CachedTranscript in
                    if session.historyMode == "paginated" {
                        let page = try await repository.loadTranscriptPage(
                            for: session, includeTools: key.includeTools)
                        return CachedTranscript(session: session, page: page)
                    }
                    let history = try await repository.loadTranscript(
                        for: session, includeTools: key.includeTools, limit: 200)
                    return CachedTranscript(session: session, transcript: history)
                }
            } else if let provider = agentProviderRegistry?.provider(for: session.agentID) {
                task = Task { () throws -> CachedTranscript in
                    let history = try await provider.loadTranscript(
                        for: session, includeTools: key.includeTools, limit: 200)
                    return CachedTranscript(session: session, transcript: history)
                }
            } else {
                throw AgentSessionFailure(message: L10n.string("%@ 对话服务当前不可用。", session.agentID.displayName))
            }
            transcriptTask = task
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard transcriptRequest == request, !Task.isCancelled,
                selectedAgent == key.agentID, selectedSessionID == key.sessionID,
                effectiveIncludeTools == key.includeTools
            else { return }
            transcriptCache.insert(result, for: key)
            displayTranscript(result, key: key)
        } catch is CancellationError {
        } catch {
            guard transcriptRequest == request else { return }
            transcript.warnings = [error.localizedDescription]
        }
    }

    func loadEarlierMessages() async {
        guard !Task.isCancelled, !isMutatingSession, !isLoadingTranscript, let session = selectedSession,
            var history = currentTranscript,
            history.canLoadEarlier
        else { return }
        let effectiveIncludeTools = includeTools && selectedAgentCapabilities.contains(.toolMessages)
        let key = TranscriptCacheKey(
            agentID: session.agentID, sessionID: session.id, includeTools: effectiveIncludeTools)
        guard displayedTranscriptKey == key else { return }
        cancelTranscriptRequest()
        let request = UUID()
        transcriptRequest = request
        isLoadingTranscript = true
        defer {
            if transcriptRequest == request {
                isLoadingTranscript = false
                transcriptTask = nil
            }
        }
        do {
            let task: Task<CachedTranscript, Error>
            if session.agentID == .codex {
                let repository = try connectedRepository()
                task = Task { () throws -> CachedTranscript in
                    if session.historyMode == "paginated" {
                        guard let cursor = history.nextCursor else { return history }
                        let page = try await repository.loadTranscriptPage(
                            for: session, includeTools: key.includeTools, cursor: cursor)
                        try history.prepend(page)
                        return history
                    }
                    let limit = min(history.legacyLimit + 300, 10_000)
                    let result = try await repository.loadTranscript(
                        for: session, includeTools: key.includeTools, limit: limit)
                    return CachedTranscript(session: session, transcript: result, legacyLimit: limit)
                }
            } else if let provider = agentProviderRegistry?.provider(for: session.agentID) {
                let limit = min(history.legacyLimit + 300, 10_000)
                task = Task { () throws -> CachedTranscript in
                    let result = try await provider.loadTranscript(
                        for: session, includeTools: key.includeTools, limit: limit)
                    return CachedTranscript(session: session, transcript: result, legacyLimit: limit)
                }
            } else {
                throw AgentSessionFailure(message: L10n.string("%@ 对话服务当前不可用。", session.agentID.displayName))
            }
            transcriptTask = task
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard transcriptRequest == request, !Task.isCancelled,
                selectedAgent == key.agentID, selectedSessionID == key.sessionID,
                effectiveIncludeTools == key.includeTools
            else { return }
            transcriptCache.insert(result, for: key)
            displayTranscript(result, key: key)
        } catch is CancellationError {
        } catch {
            guard transcriptRequest == request else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func displayTranscript(_ value: CachedTranscript, key: TranscriptCacheKey) {
        displayedTranscriptKey = key
        currentTranscript = value
        transcript = value.transcript
        canLoadEarlierMessages = value.canLoadEarlier
    }

    private func cancelTranscriptRequest() {
        transcriptRequest = UUID()
        transcriptTask?.cancel()
        transcriptTask = nil
        if isLoadingTranscript { isLoadingTranscript = false }
    }

    func requestSessionDeletion(_ session: SessionRecord) {
        guard !isDemo else {
            showToast(L10n.string("演示模式不删除真实会话"))
            return
        }
        guard canDeleteSession, session.agentID == selectedAgent, errorMessage == nil,
            let current = sessions.first(where: { $0.id == session.id && $0.agentID == selectedAgent })
        else { return }
        pendingSessionDeletion = SessionDeletionRequest(session: current, connectionID: connectionID)
    }

    func dismissAlert() {
        dismissAlert(preservingAttachedConfirmation: false)
    }

    func dismissAlertPresentation() {
        dismissAlert(preservingAttachedConfirmation: true)
    }

    private func dismissAlert(preservingAttachedConfirmation: Bool) {
        let recovery = sessionDeletionRecovery
        let preserveAttachedDetails =
            isAttachedThreadDetailsPresented
            || (preservingAttachedConfirmation && pendingSessionDeletion?.isAttachedThread == true)
        pendingSessionDeletion = nil
        pendingClaudeForceDeletion = nil
        errorMessage = nil
        sessionDeletionRecovery = recovery
        if !preserveAttachedDetails { clearAttachedThreadDetails() }
    }

    static func blockingAttachedThreadID(from error: Error) -> String? {
        guard let failure = error as? AppServerFailure, failure.code == -32600 else { return nil }
        let pattern =
            #"\Acannot delete thread while attached thread ([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}) exists; delete the attached thread first\z"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
            let match = expression.firstMatch(
                in: failure.message, range: NSRange(failure.message.startIndex..., in: failure.message)),
            let range = Range(match.range(at: 1), in: failure.message)
        else { return nil }
        let identifier = String(failure.message[range])
        return UUID(uuidString: identifier) == nil ? nil : identifier
    }

    func presentAttachedThreadDetails(_ details: AttachedThreadDeletionDetails) {
        guard details.connectionID == connectionID, !isDeletionInteractionLocked else { return }
        errorMessage = nil
        attachedThreadDeletionDetails = details
        isAttachedThreadDetailsPresented = true
    }

    func dismissAttachedThreadDetails() {
        cancelAttachedThreadMetadataRequest()
        isAttachedThreadDetailsPresented = false
    }

    func attachedThreadDetailsDidDismiss() {
        cancelAttachedThreadMetadataRequest()
        if let confirmation = queuedAttachedThreadDeletion, canConfirmSessionDeletion(confirmation) {
            queuedAttachedThreadDeletion = nil
            pendingSessionDeletion = confirmation
        } else {
            clearAttachedThreadDetails()
        }
    }

    func canDeleteAttachedThread(id: String) -> Bool {
        guard selectedAgent == .codex, canDeleteSession, !isLoadingAttachedThreadMetadata,
            isAttachedThreadDetailsPresented,
            let details = attachedThreadDeletionDetails, details.connectionID == connectionID,
            details.blockingThreadIDs.contains(id), details.metadata[id]?.id == id,
            !deletedSessionIDs.contains(id)
        else { return false }
        return true
    }

    func requestAttachedThreadDeletion(id: String) {
        guard canDeleteAttachedThread(id: id), let details = attachedThreadDeletionDetails,
            let metadata = details.metadata[id]
        else { return }
        queuedAttachedThreadDeletion = SessionDeletionRequest(
            attachedThread: metadata, detailsID: details.id, connectionID: connectionID)
        dismissAttachedThreadDetails()
    }

    func loadAttachedThreadMetadata() async {
        guard !isLoadingAttachedThreadMetadata, isAttachedThreadDetailsPresented,
            let details = attachedThreadDeletionDetails, details.connectionID == connectionID,
            let repository
        else { return }
        let request = UUID()
        attachedThreadMetadataRequest = request
        isLoadingAttachedThreadMetadata = true
        defer {
            if attachedThreadMetadataRequest == request {
                isLoadingAttachedThreadMetadata = false
                attachedThreadMetadataTask = nil
            }
        }
        for identifier in details.blockingThreadIDs {
            guard !Task.isCancelled, attachedThreadMetadataRequest == request,
                attachedThreadDeletionDetails?.id == details.id, connectionID == details.connectionID
            else { return }
            attachedThreadDeletionDetails?.metadataErrors.removeValue(forKey: identifier)
            let task = Task { try await repository.readThreadMetadata(id: identifier) }
            attachedThreadMetadataTask = task
            do {
                let metadata = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                guard !Task.isCancelled, attachedThreadMetadataRequest == request,
                    attachedThreadDeletionDetails?.id == details.id, connectionID == details.connectionID
                else { return }
                attachedThreadDeletionDetails?.metadata[identifier] = metadata
            } catch is CancellationError {
                return
            } catch {
                guard attachedThreadMetadataRequest == request, attachedThreadDeletionDetails?.id == details.id,
                    connectionID == details.connectionID
                else { return }
                attachedThreadDeletionDetails?.metadata.removeValue(forKey: identifier)
                attachedThreadDeletionDetails?.metadataErrors[identifier] = error.localizedDescription
            }
        }
    }

    private func cancelAttachedThreadMetadataRequest() {
        attachedThreadMetadataRequest = UUID()
        attachedThreadMetadataTask?.cancel()
        attachedThreadMetadataTask = nil
        isLoadingAttachedThreadMetadata = false
    }

    private func clearAttachedThreadDetails() {
        cancelAttachedThreadMetadataRequest()
        attachedThreadDeletionDetails = nil
        isAttachedThreadDetailsPresented = false
        queuedAttachedThreadDeletion = nil
    }

    private func canConfirmSessionDeletion(_ confirmation: SessionDeletionRequest) -> Bool {
        guard selectedAgentCapabilities.contains(.delete), confirmation.connectionID == connectionID else {
            return false
        }
        switch confirmation.source {
        case .listedSessions:
            if confirmation.isBatch {
                let visibleSessions = Dictionary(
                    self.visibleSessions.filter { $0.agentID == selectedAgent }
                        .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                return confirmation.sessions.allSatisfy { target in
                    guard let current = visibleSessions[target.id] else { return false }
                    return ThreadMetadata(session: current) == target
                }
            }
            return confirmation.sessions.contains { target in
                sessions.contains { $0.id == target.id && $0.agentID == selectedAgent }
            }
        case .missingProject(let projectPath, let agent):
            guard selectedAgent == agent, !isProjectDirectoryPresent(at: projectPath) else { return false }
            let canonicalPath = ProjectPath.canonical(projectPath)
            let projectSessions = sessions.filter {
                $0.agentID == agent && ProjectPath.canonical($0.projectPath) == canonicalPath
            }
            let targetsByID = Dictionary(
                confirmation.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            guard !projectSessions.isEmpty, targetsByID.count == confirmation.sessions.count,
                Set(targetsByID.keys) == Set(projectSessions.map(\.id))
            else { return false }
            return projectSessions.allSatisfy { current in
                guard let target = targetsByID[current.id] else { return false }
                return ThreadMetadata(session: current) == target
            }
        case .inspectedAttachedThread(let detailsID):
            guard selectedAgent == .codex, confirmation.sessions.count == 1,
                let details = attachedThreadDeletionDetails,
                details.id == detailsID, details.connectionID == connectionID,
                details.blockingThreadIDs.contains(confirmation.session.id),
                !deletedSessionIDs.contains(confirmation.session.id)
            else { return false }
            return details.metadata[confirmation.session.id] == confirmation.session
        }
    }

    private func isProjectDirectoryPresent(at path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    @discardableResult
    func requestMissingProjectSessionDeletion(path: String) -> Bool {
        let agent = selectedAgent
        guard !isDemo, selectedAgentCapabilities.contains(.delete),
            !isLoading, !isMutatingSession, !isLaunching, errorMessage == nil, pendingSessionDeletion == nil,
            !isProjectDirectoryPresent(at: path)
        else { return false }
        if agent == .claudeCode,
            !(agentProviderRegistry?.provider(for: agent) is any ForceDeletingAgentSessionProvider)
        {
            return false
        }

        let canonicalPath = ProjectPath.canonical(path)
        guard !canonicalPath.isEmpty,
            projects.contains(where: { ProjectPath.canonical($0.path) == canonicalPath && !$0.exists })
        else { return false }

        let projectSessions = sessions.filter {
            $0.agentID == agent && ProjectPath.canonical($0.projectPath) == canonicalPath
        }
        guard !projectSessions.isEmpty else { return false }

        pendingSessionDeletion = SessionDeletionRequest(
            sessions: projectSessions, connectionID: connectionID,
            missingProjectPath: canonicalPath, agent: agent)
        return true
    }

    @discardableResult
    func requestOpenCodeProjectSessionDeletion(_ path: String) -> Bool {
        guard selectedAgent == .openCode else { return false }
        return requestMissingProjectSessionDeletion(path: path)
    }

    private func preserveAttachedThreadDeletionDetails(_ identifiers: [String], connectionID: UUID) {
        guard !identifiers.isEmpty, let errorMessage else { return }
        attachedThreadDeletionDetails = AttachedThreadDeletionDetails(
            connectionID: connectionID, message: errorMessage,
            blockingThreadIDs: identifiers)
    }

    func toggleBatchSelectionMode() {
        guard canBatchSelect else { return }
        isBatchSelecting.toggle()
        batchSelectedSessionIDs = []
    }

    func toggleBatchSelection(_ session: SessionRecord) {
        guard canBatchSelect, isBatchSelecting, visibleSessions.contains(where: { $0.id == session.id }) else { return }
        if batchSelectedSessionIDs.contains(session.id) {
            batchSelectedSessionIDs.remove(session.id)
        } else {
            batchSelectedSessionIDs.insert(session.id)
        }
    }

    func selectAllVisibleSessions() {
        guard canBatchSelect, isBatchSelecting else { return }
        batchSelectedSessionIDs = Set(visibleSessions.map(\.id))
    }

    func invertBatchSelection() {
        guard canBatchSelect, isBatchSelecting else { return }
        batchSelectedSessionIDs = Set(visibleSessions.map(\.id)).subtracting(batchSelectedSessionIDs)
    }

    func requestBatchSessionDeletion() {
        guard !isDemo else {
            showToast(L10n.string("演示模式不删除真实会话"))
            return
        }
        guard canBatchDelete, isBatchSelecting, errorMessage == nil else { return }
        let targets = visibleSessions.filter {
            batchSelectedSessionIDs.contains($0.id) && $0.agentID == selectedAgent
        }
        guard !targets.isEmpty else { return }
        pendingSessionDeletion = SessionDeletionRequest(
            sessions: targets, connectionID: connectionID, isBatch: true, isArchivedBatch: scope == .archived)
    }

    private func reconcileBatchSelection() {
        guard isBatchSelecting else { return }
        let visibleIDs = Set(visibleSessions.map(\.id))
        if !batchSelectedSessionIDs.isSubset(of: visibleIDs) {
            batchSelectedSessionIDs.formIntersection(visibleIDs)
        }
    }

    func confirmSessionDeletion(_ confirmation: SessionDeletionRequest) async {
        await performSessionDeletion(
            confirmation, forceClaudeSidecar: confirmation.missingProjectAgent == .claudeCode)
    }

    private func recordDeletionDiagnostic(
        _ event: String,
        agent: AgentID,
        session: SessionRecord? = nil,
        sessionID: String? = nil,
        projectPath: String? = nil,
        blockerID: String? = nil,
        fields: [String: String] = [:]
    ) {
        guard let diagnosticLog else { return }
        var safeFields: [String: String] = ["agent_id": agent.rawValue]
        for (key, value) in fields {
            let normalizedKey = key.lowercased().filter { $0.isLetter || $0.isNumber }
            if normalizedKey == "blockerid" {
                safeFields["blocking_session_id_token"] = diagnosticLog.projectToken(for: value)
            } else if normalizedKey == "requestid", UUID(uuidString: value) != nil {
                safeFields["request_id"] = value
            } else if Self.deletionDiagnosticSafeStringFields.contains(normalizedKey),
                value.range(of: "^[A-Za-z0-9_.-]{1,100}$", options: .regularExpression) != nil
            {
                safeFields[key] = value
            } else if Self.deletionDiagnosticBooleanFields.contains(normalizedKey),
                value == "true" || value == "false"
            {
                safeFields[key] = value
            } else if Self.isDeletionDiagnosticNumericField(normalizedKey), Int(value) != nil {
                safeFields[key] = value
            }
        }
        if let session {
            safeFields["session_id_token"] = diagnosticLog.projectToken(for: session.id)
            safeFields["project_token"] = diagnosticLog.projectToken(for: session.projectPath)
        } else {
            if let sessionID { safeFields["session_id_token"] = diagnosticLog.projectToken(for: sessionID) }
            if let projectPath { safeFields["project_token"] = diagnosticLog.projectToken(for: projectPath) }
        }
        if let blockerID { safeFields["blocking_session_id_token"] = diagnosticLog.projectToken(for: blockerID) }
        diagnosticLog.record("session.delete.\(event)", fields: safeFields)
    }

    private static let deletionDiagnosticSafeStringFields: Set<String> = [
        "outcome", "reason", "failurekind", "errortype", "errordomain", "errorcode", "rpccode", "stage", "mode",
    ]
    private static let deletionDiagnosticBooleanFields: Set<String> = ["isbatch", "isarchivedbatch", "forcesidecar"]

    private static func isDeletionDiagnosticNumericField(_ key: String) -> Bool {
        key == "index" || key == "depth" || key.hasSuffix("count") || key.hasSuffix("index")
    }

    private func deletionErrorDiagnosticFields(_ error: Error, kind: String) -> [String: String] {
        var fields = AppDiagnostics.errorFields(error)
        fields["failure_kind"] = kind
        let nativeError = error as NSError
        if nativeError.domain.range(of: "^[A-Za-z][A-Za-z0-9_.-]{0,99}$", options: .regularExpression) != nil {
            fields["error_domain"] = nativeError.domain
        }
        fields["error_code"] = String(nativeError.code)
        return fields
    }

    private enum ClaudeForceDeletionHandlerReason: String {
        case validated
        case confirmationIDMismatch = "confirmation_id_mismatch"
        case demoMode = "demo_mode"
        case connectionChanged = "connection_changed"
        case singleTargetRequired = "single_target_required"
        case batchNotSupported = "batch_not_supported"
        case attachedThreadNotSupported = "attached_thread_not_supported"
        case wrongAgent = "wrong_agent"
        case deleteCapabilityUnavailable = "delete_capability_unavailable"
        case deletionUnavailable = "deletion_unavailable"
        case unsupportedRequestSource = "unsupported_request_source"
        case sessionChanged = "session_changed"
        case confirmationInvalid = "confirmation_invalid"
        case forceProviderUnavailable = "force_provider_unavailable"
    }

    func confirmClaudeForceDeletion(_ confirmation: SessionDeletionRequest) async {
        func reject(_ reason: ClaudeForceDeletionHandlerReason, message: String) {
            if pendingClaudeForceDeletion?.id == confirmation.id {
                pendingClaudeForceDeletion = nil
            }
            errorMessage = message
            recordDeletionDiagnostic(
                "force_confirmation.rejected", agent: .claudeCode,
                fields: [
                    "reason": reason.rawValue,
                    "failure_kind": reason.rawValue,
                ])
        }

        // SwiftUI may clear the pending request while dismissing the alert before
        // delivering its already-scheduled confirmation action. Only compare IDs
        // when another pending request still exists.
        if let pending = pendingClaudeForceDeletion, pending.id != confirmation.id {
            reject(
                .confirmationIDMismatch,
                message: L10n.string("强制删除确认已失效，请刷新会话列表后重试。"))
            return
        }
        guard !isDemo else {
            reject(
                .demoMode, message: L10n.string("演示模式不删除真实会话。"))
            return
        }
        guard confirmation.connectionID == connectionID else {
            reject(
                .connectionChanged,
                message: L10n.string("连接已变化，未执行强制删除。请刷新会话列表后重试。"))
            return
        }
        guard confirmation.sessions.count == 1 else {
            reject(
                .singleTargetRequired,
                message: L10n.string("强制删除确认只能用于单个会话。"))
            return
        }
        guard !confirmation.isBatch else {
            reject(
                .batchNotSupported, message: L10n.string("强制删除不支持批量会话。"))
            return
        }
        guard !confirmation.isAttachedThread else {
            reject(
                .attachedThreadNotSupported,
                message: L10n.string("强制删除不支持附属会话。"))
            return
        }
        guard selectedAgent == .claudeCode else {
            reject(
                .wrongAgent, message: L10n.string("请切换到 Claude Code 后再确认强制删除。"))
            return
        }
        guard selectedAgentCapabilities.contains(.delete) else {
            reject(
                .deleteCapabilityUnavailable,
                message: L10n.string("Claude Code 会话删除功能当前不可用。"))
            return
        }
        guard canDeleteSession else {
            reject(
                .deletionUnavailable,
                message: L10n.string("当前有其他操作正在进行，无法确认强制删除。"))
            return
        }
        guard case .listedSessions = confirmation.source else {
            reject(
                .unsupportedRequestSource,
                message: L10n.string("当前删除请求不支持 Claude 强制删除确认。"))
            return
        }
        guard
            confirmation.sessions.allSatisfy({ target in
                sessions.contains { $0.agentID == .claudeCode && ThreadMetadata(session: $0) == target }
            })
        else {
            reject(
                .sessionChanged,
                message: L10n.string("会话信息已变化，未执行强制删除。请刷新后重新确认。"))
            return
        }
        guard canConfirmSessionDeletion(confirmation) else {
            reject(
                .confirmationInvalid,
                message: L10n.string("强制删除确认已失效，请刷新会话列表后重试。"))
            return
        }
        guard agentProviderRegistry?.provider(for: .claudeCode) is any ForceDeletingAgentSessionProvider else {
            reject(
                .forceProviderUnavailable,
                message: L10n.string("Claude Code 强制删除服务当前不可用。"))
            return
        }
        recordDeletionDiagnostic(
            "force_confirmation.accepted", agent: .claudeCode,
            fields: ["reason": ClaudeForceDeletionHandlerReason.validated.rawValue])
        await performSessionDeletion(confirmation, forceClaudeSidecar: true)
    }

    private func performSessionDeletion(_ confirmation: SessionDeletionRequest, forceClaudeSidecar: Bool) async {
        guard !isDemo, canDeleteSession else { return }
        guard canConfirmSessionDeletion(confirmation) else {
            if confirmation.missingProjectPath != nil {
                pendingSessionDeletion = nil
                errorMessage = L10n.string(
                    "项目目录或关联会话已变化，未执行删除。请刷新后重新确认。")
            }
            return
        }
        pendingSessionDeletion = nil
        pendingClaudeForceDeletion = nil
        let agent = selectedAgent
        var repository: SessionRepository?
        var provider: (any AgentSessionProvider)?
        if agent == .codex {
            do { repository = try connectedRepository() } catch {
                errorMessage = L10n.string("删除会话失败：%@", error.localizedDescription)
                return
            }
        } else if let registeredProvider = agentProviderRegistry?.provider(for: agent) {
            provider = registeredProvider
        } else {
            errorMessage = L10n.string("%@ 会话服务当前不可用。", agent.displayName)
            return
        }
        let sourceConnection = connectionID
        let targets = confirmation.sessions
        let baseline = SessionDeletionBaseline(sessions: sessions)
        let request = UUID()
        deletionRequest = request
        deletingSessionID = confirmation.session.id
        activeDeletionBaseline = baseline
        activeDeletionProgress = SessionDeletionProgress(targetIDs: Set(targets.map(\.id)))
        errorMessage = nil
        clearAttachedThreadDetails()
        toastTask?.cancel()
        toast = nil
        refreshRequest = UUID()
        cancelTranscriptRequest()
        defer {
            if deletionRequest == request {
                deletingSessionID = nil
                activeDeletionBaseline = nil
                activeDeletionProgress = nil
                deletionAwaitingReply = false
                deletionProgressText = nil
                isLoadingTranscript = false
                refreshRevision += 1
            }
        }
        var deletedCount = 0
        var alreadyDeletedCount = 0
        var failures: [String] = []
        var blockingAttachedThreadIDs: [String] = []
        var unknownDetail: String?
        var forceDeleteConfirmation: SessionDeletionRequest?
        recordDeletionDiagnostic(
            "request.start", agent: agent, sessionID: confirmation.session.id,
            fields: [
                "request_id": request.uuidString,
                "target_count": String(targets.count),
                "is_batch": String(confirmation.isBatch),
                "is_archived_batch": String(confirmation.isArchivedBatch),
                "force_sidecar": String(forceClaudeSidecar),
            ])
        for (index, target) in targets.enumerated() {
            guard deletionRequest == request, connectionID == sourceConnection else { return }
            let targetSession = sessions.first(where: { $0.id == target.id && $0.agentID == agent })
            recordDeletionDiagnostic(
                "target.start", agent: agent, session: targetSession, sessionID: target.id,
                fields: [
                    "request_id": request.uuidString,
                    "target_index": String(index + 1),
                    "target_count": String(targets.count),
                    "force_sidecar": String(forceClaudeSidecar),
                ])
            if deletedSessionIDs.contains(target.id) {
                alreadyDeletedCount += 1
                recordDeletionDiagnostic(
                    "target.skipped", agent: agent, session: targetSession, sessionID: target.id,
                    fields: ["request_id": request.uuidString, "outcome": "already_deleted"])
                continue
            }
            if Task.isCancelled {
                failures.append(L10n.string("操作已中断，尚未请求的会话保持原样。"))
                recordDeletionDiagnostic(
                    "target.skipped", agent: agent, session: targetSession, sessionID: target.id,
                    fields: ["request_id": request.uuidString, "outcome": "cancelled_before_request"])
                break
            }
            deletingSessionID = target.id
            deletionProgressText = L10n.string("正在删除 %ld/%ld", index + 1, targets.count)
            deletionAwaitingReply = true
            recordDeletionDiagnostic(
                "provider.start", agent: agent, session: targetSession, sessionID: target.id,
                fields: [
                    "request_id": request.uuidString,
                    "target_index": String(index + 1),
                    "target_count": String(targets.count),
                    "force_sidecar": String(forceClaudeSidecar),
                ])
            do {
                if let repository {
                    try await repository.deleteSession(id: target.id)
                } else if let provider, let targetSession {
                    if forceClaudeSidecar {
                        guard let forceProvider = provider as? any ForceDeletingAgentSessionProvider,
                            agent == .claudeCode
                        else {
                            throw AgentSessionFailure(message: L10n.string("此 Agent 不支持强制移入废纸篓。"))
                        }
                        try await forceProvider.forceDeleteSession(targetSession)
                    } else {
                        try await provider.deleteSession(targetSession)
                    }
                } else {
                    throw AgentSessionFailure(message: L10n.string("会话已不存在，请刷新列表。"))
                }
                guard deletionRequest == request, connectionID == sourceConnection else { return }
                deletionAwaitingReply = false
                recordDeletionDiagnostic(
                    "provider.end", agent: agent, session: targetSession, sessionID: target.id,
                    fields: [
                        "request_id": request.uuidString,
                        "target_index": String(index + 1),
                        "outcome": "success",
                    ])
                mergeDeletionBaseline(baseline)
                removeDeletedSessions([target.id])
                deletedCount += 1
                recordDeletionDiagnostic(
                    "target.success", agent: agent, session: targetSession, sessionID: target.id,
                    fields: [
                        "request_id": request.uuidString,
                        "target_index": String(index + 1),
                        "target_count": String(targets.count),
                        "outcome": "deleted",
                    ])
            } catch {
                guard deletionRequest == request, connectionID == sourceConnection else { return }
                deletionAwaitingReply = false
                recordDeletionDiagnostic(
                    "provider.end", agent: agent, session: targetSession, sessionID: target.id,
                    fields: ["request_id": request.uuidString, "outcome": "failure"]
                        .merging(deletionErrorDiagnosticFields(error, kind: "provider_error")) { _, new in new })
                if deletedSessionIDs.contains(target.id) {
                    mergeDeletionBaseline(baseline)
                    alreadyDeletedCount += 1
                    recordDeletionDiagnostic(
                        "target.success", agent: agent, session: targetSession, sessionID: target.id,
                        fields: ["request_id": request.uuidString, "outcome": "confirmed_by_notification"])
                } else if error is AgentSessionFailure {
                    recordDeletionDiagnostic(
                        "target.failure", agent: agent, session: targetSession, sessionID: target.id,
                        fields: ["request_id": request.uuidString]
                            .merging(deletionErrorDiagnosticFields(error, kind: "provider_failure")) { _, new in new })
                    failures.append("\(target.displayTitle)：\(error.localizedDescription)")
                    activeDeletionProgress?.failures[target.id] = "\(target.displayTitle)：\(error.localizedDescription)"
                    if confirmation.isArchivedBatch { break }
                } else if let deletionError = error as? ClaudeCodeSessionProvider.DeletionError {
                    if deletionError == .unknownSidecarContents,
                        !forceClaudeSidecar,
                        targets.count == 1,
                        agent == .claudeCode,
                        let targetSession,
                        provider is any ForceDeletingAgentSessionProvider
                    {
                        forceDeleteConfirmation = SessionDeletionRequest(
                            session: targetSession, connectionID: sourceConnection)
                        recordDeletionDiagnostic(
                            "force_confirmation.required", agent: agent, session: targetSession,
                            sessionID: target.id,
                            fields: [
                                "request_id": request.uuidString,
                                "failure_kind": "unknown_sidecar_contents",
                                "target_count": String(targets.count),
                            ])
                        break
                    }
                    recordDeletionDiagnostic(
                        "target.failure", agent: agent, session: targetSession, sessionID: target.id,
                        fields: [
                            "request_id": request.uuidString, "failure_kind": "unknown_sidecar_contents",
                        ])
                    failures.append("\(target.displayTitle)：\(error.localizedDescription)")
                    activeDeletionProgress?.failures[target.id] = "\(target.displayTitle)：\(error.localizedDescription)"
                    if confirmation.isArchivedBatch { break }
                } else if provider == nil, let failure = error as? AppServerFailure, failure.code != nil {
                    recordDeletionDiagnostic(
                        "target.failure", agent: agent, session: targetSession, sessionID: target.id,
                        fields: ["request_id": request.uuidString]
                            .merging(deletionErrorDiagnosticFields(error, kind: "app_server_rejection")) { _, new in new
                            })
                    failures.append("\(target.displayTitle)：\(error.localizedDescription)")
                    activeDeletionProgress?.failures[target.id] = "\(target.displayTitle)：\(error.localizedDescription)"
                    if let identifier = Self.blockingAttachedThreadID(from: failure),
                        !blockingAttachedThreadIDs.contains(identifier)
                    {
                        blockingAttachedThreadIDs.append(identifier)
                        recordDeletionDiagnostic(
                            "attached_thread.blocker", agent: agent, session: targetSession,
                            sessionID: target.id, blockerID: identifier,
                            fields: ["request_id": request.uuidString, "failure_kind": "attached_thread"])
                    }
                    if confirmation.isArchivedBatch { break }
                } else {
                    recordDeletionDiagnostic(
                        "target.outcome_unknown", agent: agent, session: targetSession, sessionID: target.id,
                        fields: ["request_id": request.uuidString]
                            .merging(deletionErrorDiagnosticFields(error, kind: "outcome_unknown")) { _, new in new })
                    var uncertainBaseline = baseline
                    uncertainBaseline.outcomeUnknown = true
                    mergeDeletionBaseline(uncertainBaseline)
                    unknownDetail = error is CancellationError ? L10n.string("请求已中断。") : error.localizedDescription
                    break
                }
            }
        }
        if let forceDeleteConfirmation {
            pendingClaudeForceDeletion = forceDeleteConfirmation
            recordDeletionDiagnostic(
                "request.awaiting_force_confirmation", agent: agent,
                sessionID: forceDeleteConfirmation.session.id,
                fields: [
                    "request_id": request.uuidString,
                    "target_count": String(targets.count),
                    "confirmed_count": String(deletedCount + alreadyDeletedCount),
                    "failure_count": String(failures.count),
                    "unsent_count": String(max(0, targets.count - deletedCount - alreadyDeletedCount - 1)),
                    "failure_kind": "unknown_sidecar_contents",
                ])
            return
        }
        let confirmedCount = deletedCount + alreadyDeletedCount
        if let unknownDetail {
            recordDeletionDiagnostic(
                "request.summary", agent: agent, sessionID: deletingSessionID,
                fields: [
                    "request_id": request.uuidString,
                    "outcome": "unknown",
                    "target_count": String(targets.count),
                    "confirmed_count": String(confirmedCount),
                    "failure_count": String(failures.count),
                    "unknown_count": "1",
                    "unsent_count": String(max(0, targets.count - confirmedCount - failures.count - 1)),
                ])
            let summary =
                activeDeletionProgress?.summary(deletedIDs: deletedSessionIDs, uncertainID: deletingSessionID) ?? ""
            syncActiveSessionSnapshot()
            presentDeletionRecovery(
                .outcomeUnknown,
                message: L10n.string("无法确认删除结果，请先刷新会话列表。%@%@", summary, unknownDetail))
            preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
            return
        }
        let unsentCount = max(0, targets.count - confirmedCount - failures.count)
        recordDeletionDiagnostic(
            "request.summary", agent: agent, sessionID: confirmation.session.id,
            fields: [
                "request_id": request.uuidString,
                "outcome": failures.isEmpty ? "confirmed" : "partial_failure",
                "target_count": String(targets.count),
                "confirmed_count": String(confirmedCount),
                "failure_count": String(failures.count),
                "unknown_count": "0",
                "unsent_count": String(unsentCount),
            ])
        guard confirmedCount > 0 else {
            errorMessage = L10n.string("删除会话失败：%@", failures.joined(separator: "\n"))
            preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
            return
        }
        if let projectPath = confirmation.missingProjectPath, failures.isEmpty,
            confirmedCount == targets.count
        {
            removeProjectFromSidebar(projectPath)
        }
        do {
            deletionProgressText = L10n.string("正在更新会话列表")
            recordDeletionDiagnostic(
                "refresh.start", agent: agent, sessionID: confirmation.session.id,
                fields: ["request_id": request.uuidString, "reason": "post_delete"])
            diagnostics.recordRefreshStarted(reason: "post_delete", showSubagents: true)
            let eventRevision = sessionEventRevision
            let snapshot = try await loadSessionSnapshot(agent: agent, showSubagents: true)
            if agent == .codex { recordThreadListResult(snapshot, connection: sourceConnection) }
            guard deletionRequest == request, connectionID == sourceConnection else { return }
            acceptCompleteSnapshot(snapshot, since: eventRevision)
            recordSessionDiagnostics(reason: "post_delete")
            recordDeletionDiagnostic(
                "refresh.success", agent: agent, sessionID: confirmation.session.id,
                fields: [
                    "request_id": request.uuidString,
                    "session_count": String(snapshot.sessions.count),
                ])
            if failures.isEmpty {
                if confirmation.isAttachedThread {
                    showToast(L10n.string("此附属会话已永久删除，可再次删除原会话"))
                } else if agent == .codex {
                    showToast(
                        targets.count == 1
                            ? L10n.string("会话已永久删除")
                            : L10n.string("已删除 %ld 个所选会话", confirmedCount))
                } else if agent == .claudeCode {
                    showToast(
                        targets.count == 1
                            ? L10n.string("会话已移入废纸篓")
                            : L10n.string("已将 %ld 个所选会话移入废纸篓", confirmedCount))
                } else {
                    showToast(
                        targets.count == 1
                            ? L10n.string("会话已永久删除")
                            : L10n.string("已删除 %ld 个所选会话", confirmedCount))
                }
            } else {
                if agent == .codex {
                    errorMessage = L10n.string(
                        "已删除 %ld 个所选会话，%ld 项删除失败：\n%@",
                        confirmedCount, failures.count, failures.joined(separator: "\n"))
                } else if agent == .claudeCode {
                    errorMessage = L10n.string(
                        "已将 %ld 个所选会话移入废纸篓，%ld 项失败：\n%@",
                        confirmedCount, failures.count, failures.joined(separator: "\n"))
                } else {
                    errorMessage = L10n.string(
                        "已删除 %ld 个所选会话，%ld 项删除失败：\n%@",
                        confirmedCount, failures.count, failures.joined(separator: "\n"))
                }
                preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
            }
        } catch {
            diagnostics.recordRefreshFailure(error, reason: "post_delete")
            guard deletionRequest == request, connectionID == sourceConnection else { return }
            recordDeletionDiagnostic(
                "refresh.failure", agent: agent, sessionID: confirmation.session.id,
                fields: ["request_id": request.uuidString]
                    .merging(deletionErrorDiagnosticFields(error, kind: "post_delete_refresh_failure")) { _, new in new
                    })
            warnings = [L10n.string("会话已删除，但列表尚未完全更新。请手动刷新以确认派生子会话。")]
            let summary =
                targets.count == 1
                ? ""
                : L10n.string("已确认删除 %ld 项，明确失败 %ld 项。", confirmedCount, failures.count)
            let attachedFailures = blockingAttachedThreadIDs.isEmpty ? "" : "\n" + failures.joined(separator: "\n")
            presentDeletionRecovery(
                .deletedNeedsRefresh,
                message: L10n.string(
                    "会话已删除，但列表刷新失败：%@%@%@", summary, error.localizedDescription, attachedFailures))
            preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
        }
    }

    private func removeDeletedSessions(_ identifiers: Set<String>) {
        deletedSessionIDs.formUnion(identifiers)
        for identifier in identifiers { sessionEventOverlays.removeValue(forKey: identifier) }
        rememberProjects(from: sessions)
        let favoriteIDs = preferences.favoriteSessionIDs(for: selectedAgent)
        guard sessions.contains(where: { identifiers.contains($0.id) }) || !favoriteIDs.isDisjoint(with: identifiers)
        else {
            syncActiveSessionSnapshot()
            return
        }
        sessions.removeAll { identifiers.contains($0.id) }
        preferences.setFavoriteSessionIDs(favoriteIDs.subtracting(identifiers), for: selectedAgent)
        if let pendingSessionDeletion, pendingSessionDeletion.sessions.allSatisfy({ deletedSessionIDs.contains($0.id) })
        {
            self.pendingSessionDeletion = nil
        }
        clearTranscriptHistory()
        if let path = selectedProject, !sessions.contains(where: { $0.projectPath == path }) {
            navigation = .scope(.all)
        }
        reconcileSelection()
        persistSelection()
        refreshRevision += 1
        syncActiveSessionSnapshot()
    }

    func refreshAfterSessionDeletion() async {
        guard !isLoading, !isMutatingSession else { return }
        guard deletionRecoveryBaseline != nil else {
            await refresh()
            return
        }
        let request = UUID()
        refreshRequest = request
        isRefreshingAfterDeletion = true
        deletionProgressText = L10n.string("正在更新会话列表")
        isLoading = true
        errorMessage = nil
        cancelTranscriptRequest()
        diagnostics.recordRefreshStarted(reason: "deletion_recovery", showSubagents: true)
        defer {
            if refreshRequest == request {
                isRefreshingAfterDeletion = false
                deletionProgressText = nil
                isLoading = false
                isLoadingTranscript = false
                refreshRevision += 1
            }
        }
        do {
            let sourceConnection = connectionID
            let eventRevision = sessionEventRevision
            let agent = selectedAgent
            let snapshot = try await loadSessionSnapshot(agent: agent, showSubagents: true)
            if agent == .codex { recordThreadListResult(snapshot, connection: sourceConnection) }
            guard refreshRequest == request, connectionID == sourceConnection, !Task.isCancelled else { return }
            acceptCompleteSnapshot(snapshot, since: eventRevision)
            recordSessionDiagnostics(reason: "deletion_recovery")
            showToast(L10n.string("会话列表已更新"))
        } catch {
            diagnostics.recordRefreshFailure(error, reason: "deletion_recovery")
            guard refreshRequest == request else { return }
            let recovery: SessionDeletionRecovery =
                deletionRecoveryBaseline?.outcomeUnknown == true ? .outcomeUnknown : .deletedNeedsRefresh
            presentDeletionRecovery(
                recovery,
                message: L10n.string("会话列表刷新失败，尚未重新发送删除请求。%@", error.localizedDescription))
        }
    }

    private func mergeDeletionBaseline(_ baseline: SessionDeletionBaseline) {
        if deletionRecoveryBaseline == nil {
            deletionRecoveryBaseline = baseline
        } else {
            deletionRecoveryBaseline?.merge(baseline)
        }
    }

    private func presentDeletionRecovery(_ recovery: SessionDeletionRecovery, message: String) {
        errorMessage = message
        sessionDeletionRecovery = recovery
    }

    private func acceptCompleteSnapshot(_ snapshot: SessionSnapshot, since eventRevision: Int) {
        let records = mergedSessions(from: snapshot, since: eventRevision)
        if let baseline = deletionRecoveryBaseline {
            let remainingIDs = Set(records.map(\.id))
            let remainingProjects = Set(records.map(\.projectPath))
            let missingIDs = baseline.sessionIDs.subtracting(remainingIDs)
            deletedSessionIDs.formUnion(missingIDs)
            preferences.setFavoriteSessionIDs(
                preferences.favoriteSessionIDs(for: selectedAgent).subtracting(missingIDs), for: selectedAgent)
            preferences.favoriteProjects.subtract(baseline.projectPaths.subtracting(remainingProjects))
            if let path = selectedProject, baseline.projectPaths.contains(ProjectPath.canonical(path)),
                !remainingProjects.contains(ProjectPath.canonical(path))
            {
                navigation = .scope(.all)
            }
        }
        deletionRecoveryBaseline = nil
        sessionDeletionRecovery = nil
        sessions = records
        rememberProjects(from: sessions)
        warnings = snapshot.warnings
        lastRefreshed = Date()
        clearTranscriptHistory()
        reconcileSelection()
        persistSelection()
        activeSessionSnapshotKey = sessionSnapshotCacheKey(
            agent: selectedAgent, showSubagents: preferences.showSubagents)
        if let activeSessionSnapshotKey {
            cacheActiveSessionSnapshot(
                for: activeSessionSnapshotKey, requiresRefresh: false, refreshedAt: lastRefreshed)
        }
    }

    private func mergedSessions(from snapshot: SessionSnapshot, since eventRevision: Int) -> [SessionRecord] {
        var records: [String: SessionRecord] = [:]
        for session in snapshot.sessions where !deletedSessionIDs.contains(session.id) { records[session.id] = session }
        for (identifier, overlay) in sessionEventOverlays
        where overlay.revision > eventRevision && !deletedSessionIDs.contains(identifier) {
            if let session = overlay.session { records[identifier] = session }
            if let archived = overlay.archived {
                if records[identifier] == nil { records[identifier] = sessions.first { $0.id == identifier } }
                records[identifier]?.isArchived = archived
            }
        }
        sessionEventOverlays = sessionEventOverlays.filter { $0.value.revision > eventRevision }
        return records.values.sorted {
            $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
        }
    }

    private func rememberProjects(from sessions: [SessionRecord]) {
        guard !isDemo else { return }
        let paths = Set(
            SessionQuery.projects(
                sessions: sessions, favorites: [], showSubagents: preferences.showSubagents
            ).map { ProjectPath.canonical($0.path) })
        let newPaths = paths.subtracting(preferences.knownProjects)
        guard !newPaths.isEmpty else { return }
        var updatedPreferences = preferences
        updatedPreferences.knownProjects.formUnion(newPaths)
        preferences = updatedPreferences
        savePreferences()
    }

    private func recordSessionEvent(_ session: SessionRecord) {
        guard !deletedSessionIDs.contains(session.id) else { return }
        sessionEventRevision += 1
        sessionEventOverlays[session.id] = SessionEventOverlay(
            revision: sessionEventRevision, session: session,
            archived: sessionEventOverlays[session.id]?.archived)
        var current = session
        if let archived = sessionEventOverlays[session.id]?.archived { current.isArchived = archived }
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = current
        } else {
            sessions.append(current)
        }
        rememberProjects(from: [current])
        reconcileSelection()
        syncActiveSessionSnapshot()
    }

    private func recordArchiveEvent(id: String, archived: Bool, session: SessionRecord? = nil) {
        guard !deletedSessionIDs.contains(id) else { return }
        sessionEventRevision += 1
        var current = session ?? sessions.first { $0.id == id }
        current?.isArchived = archived
        sessionEventOverlays[id] = SessionEventOverlay(
            revision: sessionEventRevision, session: current, archived: archived)
        if let current {
            if let index = sessions.firstIndex(where: { $0.id == id }) {
                sessions[index] = current
            } else {
                sessions.append(current)
            }
            rememberProjects(from: [current])
        }
        reconcileSelection()
        syncActiveSessionSnapshot()
    }

    func setSessionArchived(_ session: SessionRecord, archived: Bool) async {
        _ = await performSessionArchive(session, archived: archived, batchRequest: nil)
    }

    private func performSessionArchive(
        _ session: SessionRecord, archived: Bool, batchRequest: UUID?
    ) async -> String? {
        guard !isDemo else {
            showToast(L10n.string("演示模式不修改真实会话"))
            return L10n.string("演示模式不修改真实会话")
        }
        let isAuthorizedBatch = batchRequest != nil && isBatchArchiving && batchArchiveRequest == batchRequest
        guard session.agentID == selectedAgent, (canArchiveSession || isAuthorizedBatch),
            let current = sessions.first(where: { $0.id == session.id && $0.agentID == selectedAgent }),
            current.isArchived != archived
        else { return nil }
        let agent = selectedAgent
        var repository: SessionRepository?
        var provider: (any AgentSessionProvider)?
        if agent == .codex {
            do { repository = try connectedRepository() } catch {
                errorMessage = error.localizedDescription
                return error.localizedDescription
            }
        } else if let registeredProvider = agentProviderRegistry?.provider(for: agent) {
            provider = registeredProvider
        } else {
            errorMessage = L10n.string("%@ 会话服务当前不可用。", agent.displayName)
            return errorMessage
        }
        let sourceConnection = connectionID
        let request = UUID()
        archiveRequest = request
        archivingSessionID = current.id
        isRestoringSession = !archived
        pendingSessionDeletion = nil
        pendingClaudeForceDeletion = nil
        errorMessage = nil
        cancelTranscriptRequest()
        defer {
            if archiveRequest == request {
                archivingSessionID = nil
                isRestoringSession = false
                archiveAwaitingReply = false
                isLoadingTranscript = false
                refreshRevision += 1
            }
        }
        let action = archived ? L10n.string("归档") : L10n.string("取消归档")
        archiveAwaitingReply = true
        do {
            if archived {
                if let repository {
                    try await repository.archiveSession(id: current.id)
                } else if let provider {
                    try await provider.archiveSession(current)
                }
                guard archiveRequest == request, connectionID == sourceConnection else { return nil }
                archiveAwaitingReply = false
                recordArchiveEvent(id: current.id, archived: true)
            } else {
                var restored = current
                if let repository {
                    restored = try await repository.unarchiveSession(id: current.id)
                } else if let provider {
                    try await provider.unarchiveSession(current)
                    restored.isArchived = false
                }
                guard archiveRequest == request, connectionID == sourceConnection else { return nil }
                archiveAwaitingReply = false
                recordArchiveEvent(id: current.id, archived: false, session: restored)
            }
            persistSelection()
            do {
                diagnostics.recordRefreshStarted(reason: "post_archive", showSubagents: true)
                let eventRevision = sessionEventRevision
                let snapshot = try await loadSessionSnapshot(agent: agent, showSubagents: true)
                if agent == .codex { recordThreadListResult(snapshot, connection: sourceConnection) }
                guard archiveRequest == request, connectionID == sourceConnection else { return nil }
                acceptCompleteSnapshot(snapshot, since: eventRevision)
                recordSessionDiagnostics(reason: "post_archive")
                showToast(L10n.string("会话已%@", action))
                return nil
            } catch {
                diagnostics.recordRefreshFailure(error, reason: "post_archive")
                guard archiveRequest == request, connectionID == sourceConnection else { return nil }
                warnings = [L10n.string("目标会话已%@，请刷新列表以核对其他会话状态。", action)]
                errorMessage = L10n.string("会话已%@，但列表刷新失败：%@", action, error.localizedDescription)
                return errorMessage
            }
        } catch {
            guard archiveRequest == request, connectionID == sourceConnection else { return nil }
            archiveAwaitingReply = false
            if (error as? AppServerFailure)?.code != nil || error is AgentSessionFailure {
                errorMessage = L10n.string("%@会话失败：%@", action, error.localizedDescription)
            } else {
                let detail = error is CancellationError ? L10n.string("请求已中断。") : error.localizedDescription
                syncActiveSessionSnapshot()
                errorMessage = L10n.string("无法确认%@结果，请先刷新会话列表。%@", action, detail)
            }
            return errorMessage
        }
    }

    func setBatchSessionsArchived(archived: Bool) async {
        guard !isDemo else {
            showToast(L10n.string("演示模式不修改真实会话"))
            return
        }
        guard canBatchSelect, isBatchSelecting, selectedAgentCapabilities.contains(.archive),
            !batchSelectedSessionIDs.isEmpty
        else { return }
        let targets = visibleSessions.filter {
            batchSelectedSessionIDs.contains($0.id) && $0.agentID == selectedAgent && $0.isArchived != archived
        }
        guard !targets.isEmpty else { return }
        let request = UUID()
        batchArchiveRequest = request
        isBatchArchiving = true
        pendingSessionDeletion = nil
        pendingClaudeForceDeletion = nil
        errorMessage = nil
        defer {
            if batchArchiveRequest == request {
                batchArchiveRequest = nil
                isBatchArchiving = false
                refreshRevision += 1
            }
        }

        var failures: [String] = []
        var successCount = 0
        for target in targets {
            guard batchArchiveRequest == request, target.agentID == selectedAgent else { return }
            if Task.isCancelled {
                failures.append(L10n.string("操作已中断，尚未请求的会话保持原样。"))
                break
            }
            if let failure = await performSessionArchive(target, archived: archived, batchRequest: request) {
                failures.append("\(target.displayTitle)：\(failure)")
            } else {
                successCount += 1
            }
        }
        if !failures.isEmpty {
            errorMessage = failures.joined(separator: "\n")
        } else if successCount > 0 {
            showToast(L10n.string("会话已%@", L10n.string(archived ? "归档" : "取消归档")))
        }
    }

    private func clearTranscriptHistory() {
        cancelTranscriptRequest()
        transcriptCache.removeAll()
        clearDisplayedTranscript()
    }

    private func clearDisplayedTranscript() {
        displayedTranscriptKey = nil
        currentTranscript = nil
        transcript = Transcript(messages: [])
        canLoadEarlierMessages = false
    }

    func toggleFavorite(_ session: SessionRecord) {
        guard !isMutatingSession, !isLoading, session.agentID == selectedAgent else { return }
        var favoriteIDs = preferences.favoriteSessionIDs(for: selectedAgent)
        if favoriteIDs.contains(session.id) {
            favoriteIDs.remove(session.id)
        } else {
            favoriteIDs.insert(session.id)
        }
        preferences.setFavoriteSessionIDs(favoriteIDs, for: selectedAgent)
        savePreferences()
        reconcileSelection()
    }

    func toggleProjectFavorite(_ path: String) {
        guard !isMutatingSession, !isLoading else { return }
        var favoritePaths = preferences.favoriteProjectPaths(for: selectedAgent)
        if favoritePaths.contains(path) {
            favoritePaths.remove(path)
        } else {
            favoritePaths.insert(path)
        }
        preferences.setFavoriteProjectPaths(favoritePaths, for: selectedAgent)
        savePreferences()
    }

    func chooseProjectFolder() {
        guard canAddProject else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.string("添加项目")
        panel.message = L10n.string("选择项目文件夹，添加后即可新建 Codex 会话。")
        panel.prompt = L10n.string("添加")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, canAddProject, let url = panel.url else { return }
        addProject(url.path)
    }

    func addProject(_ path: String) {
        guard canAddProject else { return }
        var isDirectory: ObjCBool = false
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            FileManager.default.fileExists(
                atPath: ProjectPath.canonical(path), isDirectory: &isDirectory), isDirectory.boolValue
        else {
            errorMessage = L10n.string("请选择有效的项目文件夹。")
            return
        }
        let canonicalPath = ProjectPath.canonical(path)
        var updatedPreferences = preferences
        updatedPreferences.knownProjects.insert(canonicalPath)
        updatedPreferences.removedProjects = Set(
            updatedPreferences.removedProjects.filter { ProjectPath.canonical($0) != canonicalPath })
        preferences = updatedPreferences
        navigation = .project(canonicalPath)
        search = ""
        showArchivedInProject = false
        reconcileSelection()
        persistSelection()
    }

    func isProjectRemoved(_ path: String) -> Bool {
        let canonicalPath = ProjectPath.canonical(path)
        return preferences.removedProjects.contains { ProjectPath.canonical($0) == canonicalPath }
    }

    func archivedSessionCount(in projectPath: String) -> Int {
        sessions.filter {
            $0.projectPath == projectPath && $0.isArchived && (preferences.showSubagents || !$0.isSubagent)
        }.count
    }

    func removeProject(_ path: String) {
        guard !isMutatingSession, !isLoading else { return }
        removeProjectFromSidebar(path)
    }

    private func removeProjectFromSidebar(_ path: String) {
        let canonicalPath = ProjectPath.canonical(path)
        preferences.removedProjects = Set(preferences.removedProjects.map(ProjectPath.canonical))
        preferences.removedProjects.insert(canonicalPath)
        var favoritePaths = preferences.favoriteProjectPaths(for: selectedAgent)
        favoritePaths = Set(favoritePaths.filter { ProjectPath.canonical($0) != canonicalPath })
        preferences.setFavoriteProjectPaths(favoritePaths, for: selectedAgent)
        if selectedProject.map(ProjectPath.canonical) == canonicalPath {
            navigation = .scope(.all)
            preferences.selectedProject = nil
            preferences.scope = SessionScope.all.rawValue
        }
        isBatchSelecting = false
        batchSelectedSessionIDs = []
        persistSelection()
    }

    func restoreProject(_ path: String, selecting session: SessionRecord? = nil) {
        guard !isMutatingSession, !isLoading else { return }
        let canonicalPath = ProjectPath.canonical(path)
        preferences.removedProjects = Set(
            preferences.removedProjects.filter {
                ProjectPath.canonical($0) != canonicalPath
            })
        navigation = .project(canonicalPath)
        if let session, session.projectPath == canonicalPath {
            showArchivedInProject = session.isArchived
            selectedSessionID = session.id
        }
        reconcileSelection()
        persistSelection()
    }

    func revealProject(_ path: String) {
        guard !isDeletionInteractionLocked else { return }
        guard FileManager.default.fileExists(atPath: path) else {
            errorMessage = L10n.string("项目文件夹已不存在：%@。你仍然可以查看已保存的对话。", path)
            return
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    func copy(_ value: String, message: String = L10n.string("已复制")) {
        guard !isDeletionInteractionLocked else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        showToast(message)
    }

    func resume(_ session: SessionRecord, in terminal: TerminalApplication? = nil) {
        guard !isMutatingSession, session.agentID == selectedAgent,
            selectedAgentCapabilities.contains(.resume)
        else { return }
        guard session.agentID != .codex else {
            launch(projectPath: session.projectPath, sessionID: session.id, terminal: terminal)
            return
        }
        guard let command = agentProviderRegistry?.provider(for: session.agentID)?.resumeCommand(for: session) else {
            errorMessage = L10n.string("无法继续 %@ 会话。", session.agentID.displayName)
            return
        }
        launch(command: command, terminal: terminal ?? preferences.terminal)
    }

    func openTerminal(_ path: String, in terminal: TerminalApplication? = nil) {
        launch(projectPath: path, terminal: terminal, shellOnly: true)
    }

    func newSession() {
        guard !isDeletionInteractionLocked else { return }
        guard selectedAgent == .codex, selectedAgentCapabilities.contains(.createSession) else { return }
        guard let path = selectedProject ?? selectedSession?.projectPath,
            projects.contains(where: { $0.path == path })
        else {
            errorMessage = L10n.string("请先添加或选择项目，再新建 Codex 会话。")
            return
        }
        launch(projectPath: path)
    }

    func copyResumeCommand(_ session: SessionRecord) {
        guard !isDeletionInteractionLocked, session.agentID == selectedAgent,
            selectedAgentCapabilities.contains(.resume)
        else { return }
        if session.agentID != .codex {
            guard let command = agentProviderRegistry?.provider(for: session.agentID)?.resumeCommand(for: session)
            else {
                return
            }
            copy(command.shellCommand, message: L10n.string("已复制继续会话命令"))
            return
        }
        let defaultHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let effectiveHome = codexHome.standardizedFileURL.resolvingSymlinksInPath()
        let inheritedHome =
            ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? defaultHome
        let overridesInheritedHome =
            !preferences.codexHomePath.isEmpty
            && effectiveHome != inheritedHome.standardizedFileURL.resolvingSymlinksInPath()
        let customHome =
            effectiveHome != defaultHome.standardizedFileURL.resolvingSymlinksInPath() || overridesInheritedHome
            ? codexHome.path : nil
        let executable = preferences.codexExecutablePath.isEmpty ? nil : preferences.codexExecutablePath
        copy(
            TerminalCommand.copiedResumeCommand(
                projectPath: session.projectPath, sessionID: session.id,
                codexHome: customHome, executable: executable), message: L10n.string("已复制继续会话命令"))
    }

    func applySettings(home: String, executable: String, showSubagents: Bool, terminal: TerminalApplication) async {
        guard !isDeletionInteractionLocked else { return }
        guard !isMutatingSession, !isLoading else {
            errorMessage = L10n.string("正在更新会话，请等待操作结束后再保存设置。")
            return
        }
        let trimmedHome = home.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedHome = (trimmedHome as NSString).expandingTildeInPath
        if !expandedHome.isEmpty && !expandedHome.hasPrefix("/") {
            errorMessage = L10n.string("Codex 数据目录需要使用绝对路径，或以 ~/ 开头。")
            return
        }
        let expandedExecutable = (executable.trimmingCharacters(in: .whitespacesAndNewlines) as NSString)
            .expandingTildeInPath
        if !expandedExecutable.isEmpty && !FileManager.default.isExecutableFile(atPath: expandedExecutable) {
            errorMessage = L10n.string("所选 Codex CLI 不可执行，请选择 codex 可执行文件。")
            return
        }
        let reconnect =
            preferences.codexHomePath != expandedHome || preferences.codexExecutablePath != expandedExecutable
        let reload = reconnect || preferences.showSubagents != showSubagents
        if reconnect {
            sessionSnapshotCache = sessionSnapshotCache.filter { $0.key.agent != .codex }
            if activeSessionSnapshotKey?.agent == .codex { activeSessionSnapshotKey = nil }
        }
        preferences.codexHomePath = expandedHome
        preferences.codexExecutablePath = expandedExecutable
        preferences.showSubagents = showSubagents
        preferences.terminal = terminal
        savePreferences()
        if reconnect {
            refreshRequest = UUID()
            transcriptRequest = UUID()
            isLoading = false
            isLoadingTranscript = false
            if selectedAgent == .codex {
                sessions = []
                activeSessionSnapshotKey = nil
            }
            transcript = Transcript(messages: [])
            warnings = []
            lastRefreshed = nil
            await shutdown()
        }
        if reload { await refresh() }
        showToast(L10n.string("设置已保存"))
    }

    func shutdown() async {
        refreshRequest = UUID()
        deletionRequest = UUID()
        archiveRequest = UUID()
        clearAttachedThreadDetails()
        pendingSessionDeletion = nil
        pendingClaudeForceDeletion = nil
        deletingSessionID = nil
        archivingSessionID = nil
        isRestoringSession = false
        isRefreshingAfterDeletion = false
        isLoading = false
        deletionProgressText = nil
        isBatchSelecting = false
        batchSelectedSessionIDs = []
        isBatchArchiving = false
        batchArchiveRequest = nil
        deletionRecoveryBaseline = nil
        activeDeletionBaseline = nil
        activeDeletionProgress = nil
        sessionDeletionRecovery = nil
        deletionAwaitingReply = false
        archiveAwaitingReply = false
        deletedSessionIDs = []
        sessionEventOverlays = [:]
        sessionEventRevision = 0
        cancelTranscriptRequest()
        transcriptCache.removeAll()
        currentTranscript = nil
        displayedTranscriptKey = nil
        connectionID = UUID()
        notificationTask?.cancel()
        notificationTask = nil
        let previousClient = client
        client = nil
        repository = nil
        await previousClient?.disconnect()
    }

    private func connectedRepository() throws -> SessionRepository {
        if let repository { return repository }
        let executable = resolvedExecutable()
        diagnostics.recordConnectionSelection(
            home: codexHome, configuredHome: preferences.codexHomePath,
            configuredExecutable: preferences.codexExecutablePath, executable: executable)
        guard let executable else {
            throw AppServerFailure(
                message: L10n.string("没有找到 Codex CLI。请在设置中选择 codex 可执行文件。会话浏览需要官方 App Server API。"))
        }
        let newClient = AppServerClient(executable: URL(fileURLWithPath: executable), home: codexHome)
        let newRepository = SessionRepository(client: newClient)
        let identifier = UUID()
        clearAttachedThreadDetails()
        connectionID = identifier
        deletedSessionIDs = []
        sessionEventOverlays = [:]
        sessionEventRevision = 0
        client = newClient
        diagnostics.resetConnection()
        repository = newRepository
        notificationTask = Task { [weak self] in
            for await notification in newClient.notifications {
                guard !Task.isCancelled, let self, self.connectionID == identifier else { return }
                self.receive(notification)
            }
        }
        return newRepository
    }

    private func loadSessionSnapshot(agent: AgentID, showSubagents: Bool) async throws -> SessionSnapshot {
        if agent == .codex {
            let repository = try connectedRepository()
            return try await repository.loadSessions(showSubagents: showSubagents)
        }
        guard let provider = agentProviderRegistry?.provider(for: agent) else {
            throw AgentSessionFailure(message: L10n.string("%@ 会话服务当前不可用。", agent.displayName))
        }
        let snapshot = try await provider.loadSessions(showSubagents: showSubagents)
        return SessionSnapshot(
            sessions: snapshot.sessions.filter { $0.agentID == agent },
            warnings: snapshot.warnings, source: snapshot.source)
    }

    func receive(_ notification: AppServerNotification) {
        let params = notification.params
        if notification.method == "connection/closed" {
            connectionClosed(
                message: params["message"].string ?? L10n.string("Codex App Server 已断开，请手动刷新以重新连接。"))
            return
        }
        if notification.method == "thread/started",
            let session = try? CodexAPIMapper.thread(params["thread"], archived: false)
        {
            recordSessionEvent(session)
            return
        }
        if notification.method == "thread/deleted", let identifier = params["threadId"].string {
            mergeDeletionBaseline(activeDeletionBaseline ?? SessionDeletionBaseline(sessions: sessions))
            removeDeletedSessions([identifier])
            return
        }
        guard let identifier = params["threadId"].string, !deletedSessionIDs.contains(identifier) else { return }
        if notification.method == "thread/archived" || notification.method == "thread/unarchived" {
            recordArchiveEvent(id: identifier, archived: notification.method == "thread/archived")
            return
        }
        guard let index = sessions.firstIndex(where: { $0.id == identifier }) else { return }
        switch notification.method {
        case "thread/status/changed": sessions[index].runtimeStatus = CodexAPIMapper.status(params["status"])
        case "thread/closed": sessions[index].runtimeStatus = .notLoaded
        case "thread/name/updated":
            sessions[index].title = params["threadName"].string ?? String(sessions[index].preview.prefix(100))
        default: return
        }
        recordSessionEvent(sessions[index])
    }

    private func connectionClosed(message: String) {
        diagnosticLog?.record("appserver.closed")
        let wasDeleting = isDeletingSession
        let wasRecovering = isRefreshingAfterDeletion
        let wasArchiving = archivingSessionID != nil
        let archiveAction = isRestoringSession ? L10n.string("取消归档") : L10n.string("归档")
        let archiveConfirmed =
            !archiveAwaitingReply
            || archivingSessionID.flatMap { sessionEventOverlays[$0]?.archived } == !isRestoringSession
        let uncertainID =
            deletionAwaitingReply && !deletedSessionIDs.contains(deletingSessionID ?? "") ? deletingSessionID : nil
        let deletionSummary =
            activeDeletionProgress?.summary(deletedIDs: deletedSessionIDs, uncertainID: uncertainID) ?? ""
        if wasDeleting, var baseline = activeDeletionBaseline {
            baseline.outcomeUnknown = deletionAwaitingReply && !deletedSessionIDs.contains(deletingSessionID ?? "")
            mergeDeletionBaseline(baseline)
        }
        refreshRequest = UUID()
        deletionRequest = UUID()
        archiveRequest = UUID()
        clearAttachedThreadDetails()
        pendingSessionDeletion = nil
        pendingClaudeForceDeletion = nil
        deletingSessionID = nil
        activeDeletionBaseline = nil
        activeDeletionProgress = nil
        archivingSessionID = nil
        isRestoringSession = false
        isRefreshingAfterDeletion = false
        isLoading = false
        deletionProgressText = nil
        deletionAwaitingReply = false
        archiveAwaitingReply = false
        isBatchSelecting = false
        batchSelectedSessionIDs = []
        isBatchArchiving = false
        batchArchiveRequest = nil
        cancelTranscriptRequest()
        connectionID = UUID()
        deletedSessionIDs = []
        sessionEventOverlays = [:]
        sessionEventRevision = 0
        notificationTask?.cancel()
        notificationTask = nil
        client = nil
        repository = nil
        for index in sessions.indices { sessions[index].runtimeStatus = .unknown }
        warnings = [message]
        if selectedAgent == .codex { syncActiveSessionSnapshot() }
        if wasDeleting || wasRecovering {
            let recovery: SessionDeletionRecovery =
                deletionRecoveryBaseline?.outcomeUnknown == true ? .outcomeUnknown : .deletedNeedsRefresh
            let confirmedDetail =
                deletionSummary.isEmpty
                ? L10n.string("会话已删除，但列表刷新失败，请先刷新会话列表。")
                : L10n.string("批量删除后列表刷新失败，请先刷新会话列表。")
            let detail =
                recovery == .outcomeUnknown
                ? L10n.string("无法确认删除结果，请先刷新会话列表。") : confirmedDetail
            presentDeletionRecovery(recovery, message: detail + deletionSummary + message)
        } else if wasArchiving {
            errorMessage =
                archiveConfirmed
                ? L10n.string("会话已%@，但列表刷新失败：%@", archiveAction, message)
                : L10n.string("无法确认%@结果，请先刷新会话列表。%@", archiveAction, message)
        }
        refreshRevision += 1
    }

    func resolvedExecutable() -> String? {
        TerminalLauncher.resolvedExecutable(configuredPath: preferences.codexExecutablePath)
    }

    func exportTranscript() {
        guard !isDeletionInteractionLocked else { return }
        guard let session = selectedSession, displayedTranscriptKey?.sessionID == session.id,
            !transcript.messages.isEmpty
        else { return }
        let panel = NSSavePanel()
        panel.title = L10n.string("导出当前已加载的对话")
        panel.nameFieldStringValue =
            String(session.displayTitle.prefix(60))
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".md"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, !isDeletionInteractionLocked, let url = panel.url else { return }
        let text = Self.exportedTranscriptMarkdown(session: session, transcript: transcript)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            showToast(L10n.string("对话已导出"))
        } catch { errorMessage = L10n.string("导出失败：%@", error.localizedDescription) }
    }

    static func exportedTranscriptMarkdown(session: SessionRecord, transcript: Transcript) -> String {
        var text =
            "# \(session.displayTitle)\n\n\(L10n.string("项目"))：\(session.projectPath)\n\n\(L10n.string("会话 ID"))：\(session.id)\n\n"
        if transcript.hasEarlierMessages { text += "> \(L10n.string("仅包含当前已加载的消息。"))\n\n" }
        text += transcript.messages.map { message in
            let role = message.role == .assistant ? AgentSwitcher.title(for: session.agentID) : message.role.label
            return "## \(role)\n\n\(message.text)"
        }.joined(separator: "\n\n---\n\n")
        return text
    }

    func exportDiagnostics() {
        guard canExportDiagnostics, let diagnosticLog else { return }
        let panel = NSSavePanel()
        panel.title = L10n.string("导出诊断日志")
        panel.message = L10n.string("仅包含运行信息、匿名项目统计和布局尺寸，不包含项目名称、路径或对话内容。")
        panel.nameFieldStringValue = "SessioX-diagnostics.jsonl"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, canExportDiagnostics, let destination = panel.url else { return }
        isExportingDiagnostics = true
        diagnosticLog.record("diagnostic.export_requested")
        Task {
            defer { isExportingDiagnostics = false }
            do {
                try await diagnosticLog.exportSnapshot(to: destination)
                if !isDeletionInteractionLocked { showToast(L10n.string("诊断日志已导出")) }
            } catch {
                diagnosticLog.record("diagnostic.export_failure", fields: AppDiagnostics.errorFields(error))
                if !isDeletionInteractionLocked { errorMessage = L10n.string("诊断日志导出失败，请重新选择保存位置。") }
            }
        }
    }

    private func launch(
        projectPath: String, sessionID: String? = nil, terminal: TerminalApplication? = nil, shellOnly: Bool = false
    ) {
        guard !isDemo else {
            showToast(L10n.string("演示模式不启动真实会话"))
            return
        }
        guard !isLaunching, !isMutatingSession else { return }
        let selectedTerminal = terminal ?? preferences.terminal
        do {
            try terminalLauncher.launch(
                projectPath: projectPath, sessionID: sessionID, terminal: selectedTerminal, shellOnly: shellOnly,
                configuredExecutable: preferences.codexExecutablePath, codexHome: codexHome,
                onStart: { isLaunching = true }
            ) { [weak self] result in
                guard let self else { return }
                if selectedTerminal != .ghostty { isLaunching = false }
                defer { if selectedTerminal == .ghostty { isLaunching = false } }
                switch result {
                case .success(let message): showToast(message)
                case .failure(let error): errorMessage = error.localizedDescription
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func launch(command: AgentResumeCommand, terminal: TerminalApplication) {
        guard !isDemo else {
            showToast(L10n.string("演示模式不启动真实会话"))
            return
        }
        guard !isLaunching, !isMutatingSession else { return }
        do {
            try terminalLauncher.launch(
                command: command, terminal: terminal,
                onStart: { isLaunching = true }
            ) { [weak self] result in
                guard let self else { return }
                isLaunching = false
                switch result {
                case .success(let message): showToast(message)
                case .failure(let error): errorMessage = error.localizedDescription
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func savePreferences() {
        guard !isDemo else { return }
        do { try preferencesFile.save(preferences) } catch {
            errorMessage = L10n.string("设置无法保存：%@", error.localizedDescription)
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}
