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
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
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

@MainActor
final class AppStore: ObservableObject {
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
    @Published private(set) var deletingSessionID: String?
    @Published private(set) var isRefreshingAfterDeletion = false
    @Published private(set) var sessionDeletionRecovery: SessionDeletionRecovery?
    @Published private(set) var attachedThreadDeletionDetails: AttachedThreadDeletionDetails?
    @Published private(set) var isAttachedThreadDetailsPresented = false
    @Published private(set) var isLoadingAttachedThreadMetadata = false
    @Published private(set) var archivingSessionID: String?
    @Published private(set) var isRestoringSession = false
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
    private var deletedSessionIDs: Set<String> = []
    private var sessionEventRevision = 0
    private var sessionEventOverlays: [String: SessionEventOverlay] = [:]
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
    private var hasRecordedAppServerResponse = false
    private var projectLayoutSignatures: [String: Set<String>] = [:]

    init(
        repository: SessionRepository? = nil, preferencesURL: URL? = nil, demo: Bool? = nil,
        diagnosticLog: DiagnosticLog? = nil
    ) {
        let demoMode = demo ?? ProcessInfo.processInfo.arguments.contains("--demo")
        isDemo = demoMode
        self.diagnosticLog = demoMode ? nil : diagnosticLog
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodexSessions", isDirectory: true)
        preferencesFile = PreferencesFile(url: preferencesURL ?? support.appendingPathComponent("preferences.json"))
        self.repository = repository
        var startupError: String?
        var startupErrorFields: [String: String]?
        if !isDemo {
            do { preferences = try preferencesFile.load() } catch {
                startupError = "应用偏好无法读取，已使用默认设置。原文件保持不变。\(error.localizedDescription)"
                startupErrorFields = Self.diagnosticErrorFields(error)
            }
        }
        preferences.appearance = (AppAppearance(rawValue: preferences.appearance) ?? .system).rawValue
        if let project = preferences.selectedProject {
            navigation = .project(project)
        } else {
            navigation = .scope(SessionScope(rawValue: preferences.scope) ?? .all)
        }
        selectedSessionID = preferences.selectedSessionID
        errorMessage = startupError
        recordStartupDiagnostics()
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
            sessions, project: selectedProject, scope: scope, search: search,
            favorites: preferences.favoriteSessions, showSubagents: preferences.showSubagents, sort: sort)
    }

    var projects: [ProjectRecord] {
        SessionQuery.projects(
            sessions: sessions, favorites: preferences.favoriteProjects,
            showSubagents: preferences.showSubagents
        )
        .filter { !isProjectRemoved($0.path) }
    }

    var selectedSession: SessionRecord? { sessions.first { $0.id == selectedSessionID } }
    var isDeletingSession: Bool { deletingSessionID != nil }
    var isDeletionInteractionLocked: Bool { isDeletingSession || isRefreshingAfterDeletion }
    var isMutatingSession: Bool { isDeletingSession || archivingSessionID != nil || isRefreshingAfterDeletion }
    var canDeleteSession: Bool { !isMutatingSession && !isLoading && !isLaunching }
    var canArchiveSession: Bool { canDeleteSession }
    var supportsBatchSelection: Bool { selectedProject != nil || scope == .archived }
    var canBatchSelect: Bool { supportsBatchSelection && canDeleteSession }
    var pageTitle: String { selectedProject.map { URL(fileURLWithPath: $0).lastPathComponent } ?? scope.title }
    var activeSessionCount: Int {
        sessions.filter { !$0.isArchived && (preferences.showSubagents || !$0.isSubagent) }.count
    }
    var appearance: AppAppearance { AppAppearance(rawValue: preferences.appearance) ?? .system }
    var canExportDiagnostics: Bool {
        diagnosticLog != nil && !isDeletionInteractionLocked && !isExportingDiagnostics
    }

    func setAppearance(_ appearance: AppAppearance) {
        guard !isDeletionInteractionLocked, preferences.appearance != appearance.rawValue else { return }
        preferences.appearance = appearance.rawValue
        diagnosticLog?.record("appearance.changed", fields: ["preference": appearance.rawValue])
        savePreferences()
    }

    func count(for scope: SessionScope) -> Int {
        SessionQuery.filter(
            sessions, project: nil, scope: scope, search: "",
            favorites: preferences.favoriteSessions, showSubagents: preferences.showSubagents
        ).count
    }

    func refresh() async {
        guard !isLoading, !isMutatingSession else { return }
        if deletionRecoveryBaseline != nil {
            await refreshAfterSessionDeletion()
            return
        }
        let request = UUID()
        refreshRequest = request
        isLoading = true
        recordRefreshStarted(reason: "launch_or_manual", showSubagents: preferences.showSubagents)
        defer { if refreshRequest == request { isLoading = false } }
        do {
            if isDemo {
                sessions = DemoData.sessions
            } else {
                let repository = try connectedRepository()
                let sourceConnection = connectionID
                let eventRevision = sessionEventRevision
                let snapshot = try await repository.loadSessions(showSubagents: preferences.showSubagents)
                recordThreadListResult(snapshot, connection: sourceConnection)
                guard refreshRequest == request, connectionID == sourceConnection, !Task.isCancelled else { return }
                sessions = mergedSessions(from: snapshot, since: eventRevision)
                warnings = snapshot.warnings
            }
            lastRefreshed = Date()
            reconcileSelection()
            cancelTranscriptRequest()
            transcriptCache.removeAll()
            refreshRevision += 1
            recordSessionDiagnostics(reason: "launch_or_manual")
        } catch is CancellationError {
            diagnosticLog?.record("session.refresh.cancelled", fields: ["reason": "launch_or_manual"])
        } catch {
            recordRefreshFailure(error, reason: "launch_or_manual")
            guard refreshRequest == request else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func recordStartupDiagnostics() {
        guard let diagnosticLog else { return }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
            let architecture = "arm64"
        #elseif arch(x86_64)
            let architecture = "x86_64"
        #else
            let architecture = "other"
        #endif
        diagnosticLog.record(
            "app.startup",
            fields: [
                "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                    ?? "unknown",
                "app_build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                "os_version": "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                "cpu_architecture": architecture,
                "cpu_count": String(ProcessInfo.processInfo.processorCount),
                "appearance_preference": appearance.rawValue,
                "effective_appearance": NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? "dark" : "light",
                "screen_scale": String(Double(NSScreen.main?.backingScaleFactor ?? 0)),
            ])
    }

    private func recordRefreshStarted(reason: String, showSubagents: Bool) {
        diagnosticLog?.record(
            "session.refresh.start", fields: ["reason": reason, "show_subagents": String(showSubagents)])
    }

    private func recordThreadListResult(_ snapshot: SessionSnapshot, connection: UUID) {
        guard let diagnosticLog, connection == connectionID else { return }
        if client != nil, !hasRecordedAppServerResponse {
            hasRecordedAppServerResponse = true
            diagnosticLog.record("appserver.ready", fields: ["evidence": "thread_list_success"])
        }
        diagnosticLog.record(
            "api.thread_list.success",
            fields: [
                "count": String(snapshot.sessions.count),
                "active_count": String(snapshot.sessions.filter { !$0.isArchived }.count),
                "archived_count": String(snapshot.sessions.filter(\.isArchived).count),
                "subagent_count": String(snapshot.sessions.filter(\.isSubagent).count),
                "warning_count": String(snapshot.warnings.count),
            ])
    }

    private func recordSessionDiagnostics(reason: String) {
        guard let diagnosticLog else { return }
        let allProjects = SessionQuery.projects(
            sessions: sessions, favorites: preferences.favoriteProjects, showSubagents: preferences.showSubagents)
        let hiddenCount = allProjects.filter { isProjectRemoved($0.path) }.count
        diagnosticLog.record(
            "session.refresh.success",
            fields: [
                "reason": reason,
                "count": String(sessions.count),
                "project_count": String(allProjects.count),
                "visible_project_count": String(allProjects.count - hiddenCount),
                "hidden_project_count": String(hiddenCount),
                "archived_count": String(sessions.filter(\.isArchived).count),
                "visible_session_count": String(visibleSessions.count),
                "project_entries_logged": String(min(allProjects.count, 100)),
            ])
        let groupedSessions = Dictionary(grouping: sessions, by: \.projectPath)
        for project in allProjects.prefix(100) {
            let records = groupedSessions[project.path] ?? []
            diagnosticLog.record(
                "session.project_summary",
                fields: [
                    "project_token": diagnosticLog.projectToken(for: project.path),
                    "name_length": String(project.name.count),
                    "path_length": String(project.path.count),
                    "active_count": String(records.filter { !$0.isArchived }.count),
                    "archived_count": String(records.filter(\.isArchived).count),
                    "exists": String(project.exists),
                    "hidden": String(isProjectRemoved(project.path)),
                ])
        }
    }

    private func recordRefreshFailure(_ error: Error, reason: String) {
        var fields = Self.diagnosticErrorFields(error)
        fields["reason"] = reason
        diagnosticLog?.record("session.refresh.failure", fields: fields)
    }

    private static func diagnosticErrorFields(_ error: Error) -> [String: String] {
        var fields = ["error_type": String(reflecting: type(of: error))]
        if let code = (error as? AppServerFailure)?.code { fields["rpc_code"] = String(code) }
        return fields
    }

    func recordProjectLayout(project: ProjectRecord, rowSize: CGSize, textSize: CGSize, colorScheme: String) {
        guard let diagnosticLog else { return }
        let token = diagnosticLog.projectToken(for: project.path)
        guard projectLayoutSignatures[token] != nil || projectLayoutSignatures.count < 100 else { return }
        let fields = [
            "project_token": token,
            "name_length": String(project.name.count),
            "path_length": String(project.path.count),
            "row_width": Self.diagnosticDimension(rowSize.width),
            "row_height": Self.diagnosticDimension(rowSize.height),
            "text_width": Self.diagnosticDimension(textSize.width),
            "text_height": Self.diagnosticDimension(textSize.height),
            "color_scheme": ["light", "dark"].contains(colorScheme) ? colorScheme : "unknown",
        ]
        let signature = fields.keys.sorted().compactMap { fields[$0] }.joined(separator: "|")
        var signatures = projectLayoutSignatures[token] ?? []
        guard signatures.count < 8, signatures.insert(signature).inserted else { return }
        projectLayoutSignatures[token] = signatures
        diagnosticLog.record("sidebar.project_layout", fields: fields)
    }

    private static func diagnosticDimension(_ value: CGFloat) -> String {
        guard value.isFinite, value >= 0, value <= 1_000_000 else { return "invalid" }
        return String(Int(value.rounded()))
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
        preferences.selectedSessionID = selectedSessionID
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
        let key = TranscriptCacheKey(sessionID: session.id, includeTools: includeTools)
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
            let repository = try connectedRepository()
            let task = Task { () throws -> CachedTranscript in
                if session.historyMode == "paginated" {
                    let page = try await repository.loadTranscriptPage(for: session, includeTools: key.includeTools)
                    return CachedTranscript(session: session, page: page)
                }
                let history = try await repository.loadTranscript(
                    for: session, includeTools: key.includeTools, limit: 200)
                return CachedTranscript(session: session, transcript: history)
            }
            transcriptTask = task
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard transcriptRequest == request, !Task.isCancelled,
                selectedSessionID == key.sessionID, includeTools == key.includeTools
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
        let key = TranscriptCacheKey(sessionID: session.id, includeTools: includeTools)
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
            let repository = try connectedRepository()
            let task = Task { () throws -> CachedTranscript in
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
            transcriptTask = task
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard transcriptRequest == request, !Task.isCancelled,
                selectedSessionID == key.sessionID, includeTools == key.includeTools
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
            showToast("演示模式不删除真实会话")
            return
        }
        guard canDeleteSession, errorMessage == nil,
            let current = sessions.first(where: { $0.id == session.id })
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
        guard canDeleteSession, !isLoadingAttachedThreadMetadata, isAttachedThreadDetailsPresented,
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
        guard confirmation.connectionID == connectionID else { return false }
        switch confirmation.source {
        case .listedSessions:
            if confirmation.isBatch {
                let visibleSessions = Dictionary(
                    self.visibleSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                return confirmation.sessions.allSatisfy { target in
                    guard let current = visibleSessions[target.id] else { return false }
                    return ThreadMetadata(session: current) == target
                }
            }
            return confirmation.sessions.contains { target in sessions.contains { $0.id == target.id } }
        case .inspectedAttachedThread(let detailsID):
            guard confirmation.sessions.count == 1, let details = attachedThreadDeletionDetails,
                details.id == detailsID, details.connectionID == connectionID,
                details.blockingThreadIDs.contains(confirmation.session.id),
                !deletedSessionIDs.contains(confirmation.session.id)
            else { return false }
            return details.metadata[confirmation.session.id] == confirmation.session
        }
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
            showToast("演示模式不删除真实会话")
            return
        }
        guard canBatchSelect, isBatchSelecting, errorMessage == nil else { return }
        let targets = visibleSessions.filter { batchSelectedSessionIDs.contains($0.id) }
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
        guard !isDemo, canDeleteSession, canConfirmSessionDeletion(confirmation) else { return }
        pendingSessionDeletion = nil
        let repository: SessionRepository
        do { repository = try connectedRepository() } catch {
            errorMessage = "删除会话失败：\(error.localizedDescription)"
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
        for (index, target) in targets.enumerated() {
            guard deletionRequest == request, connectionID == sourceConnection else { return }
            if deletedSessionIDs.contains(target.id) {
                alreadyDeletedCount += 1
                continue
            }
            if Task.isCancelled {
                failures.append("操作已中断，尚未请求的会话保持原样。")
                break
            }
            deletingSessionID = target.id
            deletionProgressText = "正在删除 \(index + 1)/\(targets.count)"
            deletionAwaitingReply = true
            do {
                try await repository.deleteSession(id: target.id)
                guard deletionRequest == request, connectionID == sourceConnection else { return }
                deletionAwaitingReply = false
                mergeDeletionBaseline(baseline)
                removeDeletedSessions([target.id])
                deletedCount += 1
            } catch {
                guard deletionRequest == request, connectionID == sourceConnection else { return }
                deletionAwaitingReply = false
                if deletedSessionIDs.contains(target.id) {
                    mergeDeletionBaseline(baseline)
                    alreadyDeletedCount += 1
                } else if let failure = error as? AppServerFailure, failure.code != nil {
                    failures.append("\(target.displayTitle)：\(error.localizedDescription)")
                    activeDeletionProgress?.failures[target.id] = "\(target.displayTitle)：\(error.localizedDescription)"
                    if let identifier = Self.blockingAttachedThreadID(from: failure),
                        !blockingAttachedThreadIDs.contains(identifier)
                    {
                        blockingAttachedThreadIDs.append(identifier)
                    }
                    if confirmation.isArchivedBatch { break }
                } else {
                    var uncertainBaseline = baseline
                    uncertainBaseline.outcomeUnknown = true
                    mergeDeletionBaseline(uncertainBaseline)
                    unknownDetail = error is CancellationError ? "请求已中断。" : error.localizedDescription
                    break
                }
            }
        }
        let confirmedCount = deletedCount + alreadyDeletedCount
        if let unknownDetail {
            let summary =
                activeDeletionProgress?.summary(deletedIDs: deletedSessionIDs, uncertainID: deletingSessionID) ?? ""
            presentDeletionRecovery(.outcomeUnknown, message: "无法确认删除结果，请先刷新会话列表。\(summary)\(unknownDetail)")
            preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
            return
        }
        guard confirmedCount > 0 else {
            errorMessage = "删除会话失败：" + failures.joined(separator: "\n")
            preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
            return
        }
        do {
            deletionProgressText = "正在更新会话列表"
            recordRefreshStarted(reason: "post_delete", showSubagents: true)
            let eventRevision = sessionEventRevision
            let snapshot = try await repository.loadSessions(showSubagents: true)
            recordThreadListResult(snapshot, connection: sourceConnection)
            guard deletionRequest == request, connectionID == sourceConnection else { return }
            acceptCompleteSnapshot(snapshot, since: eventRevision)
            recordSessionDiagnostics(reason: "post_delete")
            if failures.isEmpty {
                showToast(
                    confirmation.isAttachedThread
                        ? "此附属会话已永久删除，可再次删除原会话" : targets.count == 1 ? "会话已永久删除" : "已删除 \(confirmedCount) 个所选会话")
            } else {
                errorMessage =
                    "已删除 \(confirmedCount) 个所选会话，\(failures.count) 项删除失败：\n" + failures.joined(separator: "\n")
                preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
            }
        } catch {
            recordRefreshFailure(error, reason: "post_delete")
            guard deletionRequest == request, connectionID == sourceConnection else { return }
            warnings = ["会话已删除，但列表尚未完全更新。请手动刷新以确认派生子会话。"]
            let summary = targets.count == 1 ? "" : "已确认删除 \(confirmedCount) 项，明确失败 \(failures.count) 项。"
            let attachedFailures = blockingAttachedThreadIDs.isEmpty ? "" : "\n" + failures.joined(separator: "\n")
            presentDeletionRecovery(
                .deletedNeedsRefresh,
                message: "会话已删除，但列表刷新失败：\(summary)\(error.localizedDescription)\(attachedFailures)")
            preserveAttachedThreadDeletionDetails(blockingAttachedThreadIDs, connectionID: sourceConnection)
        }
    }

    private func removeDeletedSessions(_ identifiers: Set<String>) {
        deletedSessionIDs.formUnion(identifiers)
        for identifier in identifiers { sessionEventOverlays.removeValue(forKey: identifier) }
        guard
            sessions.contains(where: { identifiers.contains($0.id) })
                || !preferences.favoriteSessions.isDisjoint(with: identifiers)
        else { return }
        sessions.removeAll { identifiers.contains($0.id) }
        preferences.favoriteSessions.subtract(identifiers)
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
        deletionProgressText = "正在更新会话列表"
        isLoading = true
        errorMessage = nil
        cancelTranscriptRequest()
        recordRefreshStarted(reason: "deletion_recovery", showSubagents: true)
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
            let repository = try connectedRepository()
            let sourceConnection = connectionID
            let eventRevision = sessionEventRevision
            let snapshot = try await repository.loadSessions(showSubagents: true)
            recordThreadListResult(snapshot, connection: sourceConnection)
            guard refreshRequest == request, connectionID == sourceConnection, !Task.isCancelled else { return }
            acceptCompleteSnapshot(snapshot, since: eventRevision)
            recordSessionDiagnostics(reason: "deletion_recovery")
            showToast("会话列表已更新")
        } catch {
            recordRefreshFailure(error, reason: "deletion_recovery")
            guard refreshRequest == request else { return }
            let recovery: SessionDeletionRecovery =
                deletionRecoveryBaseline?.outcomeUnknown == true ? .outcomeUnknown : .deletedNeedsRefresh
            presentDeletionRecovery(recovery, message: "会话列表刷新失败，尚未重新发送删除请求。\(error.localizedDescription)")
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
            preferences.favoriteSessions.subtract(missingIDs)
            preferences.favoriteProjects.subtract(baseline.projectPaths.subtracting(remainingProjects))
        }
        deletionRecoveryBaseline = nil
        sessionDeletionRecovery = nil
        sessions = records
        warnings = snapshot.warnings
        lastRefreshed = Date()
        clearTranscriptHistory()
        reconcileSelection()
        persistSelection()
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
        reconcileSelection()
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
        }
        reconcileSelection()
    }

    func setSessionArchived(_ session: SessionRecord, archived: Bool) async {
        guard !isDemo else {
            showToast("演示模式不修改真实会话")
            return
        }
        guard canArchiveSession, let current = sessions.first(where: { $0.id == session.id }),
            current.isArchived != archived
        else { return }
        let repository: SessionRepository
        do { repository = try connectedRepository() } catch {
            errorMessage = error.localizedDescription
            return
        }
        let sourceConnection = connectionID
        let request = UUID()
        archiveRequest = request
        archivingSessionID = current.id
        isRestoringSession = !archived
        pendingSessionDeletion = nil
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
        let action = archived ? "归档" : "取消归档"
        archiveAwaitingReply = true
        do {
            if archived {
                try await repository.archiveSession(id: current.id)
                guard archiveRequest == request, connectionID == sourceConnection else { return }
                archiveAwaitingReply = false
                recordArchiveEvent(id: current.id, archived: true)
            } else {
                let restored = try await repository.unarchiveSession(id: current.id)
                guard archiveRequest == request, connectionID == sourceConnection else { return }
                archiveAwaitingReply = false
                recordArchiveEvent(id: current.id, archived: false, session: restored)
            }
            persistSelection()
            do {
                recordRefreshStarted(reason: "post_archive", showSubagents: true)
                let eventRevision = sessionEventRevision
                let snapshot = try await repository.loadSessions(showSubagents: true)
                recordThreadListResult(snapshot, connection: sourceConnection)
                guard archiveRequest == request, connectionID == sourceConnection else { return }
                acceptCompleteSnapshot(snapshot, since: eventRevision)
                recordSessionDiagnostics(reason: "post_archive")
                showToast("会话已\(action)")
            } catch {
                recordRefreshFailure(error, reason: "post_archive")
                guard archiveRequest == request, connectionID == sourceConnection else { return }
                warnings = ["目标会话已\(action)，请刷新列表以核对其他会话状态。"]
                errorMessage = "会话已\(action)，但列表刷新失败：\(error.localizedDescription)"
            }
        } catch {
            guard archiveRequest == request, connectionID == sourceConnection else { return }
            archiveAwaitingReply = false
            if let failure = error as? AppServerFailure, failure.code != nil {
                errorMessage = "\(action)会话失败：\(error.localizedDescription)"
            } else {
                let detail = error is CancellationError ? "请求已中断。" : error.localizedDescription
                errorMessage = "无法确认\(action)结果，请先刷新会话列表。\(detail)"
            }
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
        guard !isMutatingSession, !isLoading else { return }
        if preferences.favoriteSessions.contains(session.id) {
            preferences.favoriteSessions.remove(session.id)
        } else {
            preferences.favoriteSessions.insert(session.id)
        }
        savePreferences()
        reconcileSelection()
    }

    func toggleProjectFavorite(_ path: String) {
        guard !isMutatingSession, !isLoading else { return }
        if preferences.favoriteProjects.contains(path) {
            preferences.favoriteProjects.remove(path)
        } else {
            preferences.favoriteProjects.insert(path)
        }
        savePreferences()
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
        let canonicalPath = ProjectPath.canonical(path)
        preferences.removedProjects = Set(preferences.removedProjects.map(ProjectPath.canonical))
        preferences.removedProjects.insert(canonicalPath)
        preferences.favoriteProjects = Set(
            preferences.favoriteProjects.filter {
                ProjectPath.canonical($0) != canonicalPath
            })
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
            errorMessage = "项目文件夹已不存在：\(path)。你仍然可以查看已保存的对话。"
            return
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    func copy(_ value: String, message: String = "已复制") {
        guard !isDeletionInteractionLocked else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        showToast(message)
    }

    func resume(_ session: SessionRecord, in terminal: TerminalApplication? = nil) {
        guard !isMutatingSession else { return }
        launch(projectPath: session.projectPath, sessionID: session.id, terminal: terminal)
    }

    func openTerminal(_ path: String, in terminal: TerminalApplication? = nil) {
        launch(projectPath: path, terminal: terminal, shellOnly: true)
    }

    func newSession() {
        guard !isDeletionInteractionLocked else { return }
        guard let path = selectedProject ?? selectedSession?.projectPath,
            projects.contains(where: { $0.path == path })
        else {
            errorMessage = "请先在终端使用 Codex 创建会话，然后刷新并选择已有项目。"
            return
        }
        launch(projectPath: path)
    }

    func copyResumeCommand(_ session: SessionRecord) {
        guard !isDeletionInteractionLocked else { return }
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
                codexHome: customHome, executable: executable), message: "已复制继续会话命令")
    }

    func applySettings(home: String, executable: String, showSubagents: Bool, terminal: TerminalApplication) async {
        guard !isDeletionInteractionLocked else { return }
        guard !isMutatingSession, !isLoading else {
            errorMessage = "正在更新会话，请等待操作结束后再保存设置。"
            return
        }
        let trimmedHome = home.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedHome = (trimmedHome as NSString).expandingTildeInPath
        if !expandedHome.isEmpty && !expandedHome.hasPrefix("/") {
            errorMessage = "Codex 数据目录需要使用绝对路径，或以 ~/ 开头。"
            return
        }
        let expandedExecutable = (executable.trimmingCharacters(in: .whitespacesAndNewlines) as NSString)
            .expandingTildeInPath
        if !expandedExecutable.isEmpty && !FileManager.default.isExecutableFile(atPath: expandedExecutable) {
            errorMessage = "所选 Codex CLI 不可执行，请选择 codex 可执行文件。"
            return
        }
        let reconnect =
            preferences.codexHomePath != expandedHome || preferences.codexExecutablePath != expandedExecutable
        let reload = reconnect || preferences.showSubagents != showSubagents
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
            sessions = []
            transcript = Transcript(messages: [])
            warnings = []
            lastRefreshed = nil
            await shutdown()
        }
        if reload { await refresh() }
        showToast("设置已保存")
    }

    func shutdown() async {
        refreshRequest = UUID()
        deletionRequest = UUID()
        archiveRequest = UUID()
        clearAttachedThreadDetails()
        pendingSessionDeletion = nil
        deletingSessionID = nil
        archivingSessionID = nil
        isRestoringSession = false
        isRefreshingAfterDeletion = false
        isLoading = false
        deletionProgressText = nil
        isBatchSelecting = false
        batchSelectedSessionIDs = []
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
        if let diagnosticLog {
            var homeIsDirectory: ObjCBool = false
            let homeExists = FileManager.default.fileExists(atPath: codexHome.path, isDirectory: &homeIsDirectory)
            let homeSource =
                !preferences.codexHomePath.isEmpty
                ? "settings"
                : ProcessInfo.processInfo.environment["CODEX_HOME"] == nil ? "default" : "environment"
            diagnosticLog.record(
                "connection.selected",
                fields: [
                    "home_source": homeSource,
                    "home_exists": String(homeExists),
                    "home_is_directory": String(homeIsDirectory.boolValue),
                    "home_readable": String(FileManager.default.isReadableFile(atPath: codexHome.path)),
                    "cli_source": preferences.codexExecutablePath.isEmpty ? "automatic" : "settings",
                    "cli_detected": String(executable != nil),
                    "cli_executable": String(
                        executable.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false),
                    "cli_name_is_codex": String(
                        executable.map { URL(fileURLWithPath: $0).lastPathComponent == "codex" } ?? false),
                ])
        }
        guard let executable else {
            throw AppServerFailure(message: "没有找到 Codex CLI。请在设置中选择 codex 可执行文件。会话浏览需要官方 App Server API。")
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
        hasRecordedAppServerResponse = false
        repository = newRepository
        notificationTask = Task { [weak self] in
            for await notification in newClient.notifications {
                guard !Task.isCancelled, let self, self.connectionID == identifier else { return }
                self.receive(notification)
            }
        }
        return newRepository
    }

    func receive(_ notification: AppServerNotification) {
        let params = notification.params
        if notification.method == "connection/closed" {
            connectionClosed(message: params["message"].string ?? "Codex App Server 已断开，请手动刷新以重新连接。")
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
        let archiveAction = isRestoringSession ? "取消归档" : "归档"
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
        if wasDeleting || wasRecovering {
            let recovery: SessionDeletionRecovery =
                deletionRecoveryBaseline?.outcomeUnknown == true ? .outcomeUnknown : .deletedNeedsRefresh
            let confirmedDetail = deletionSummary.isEmpty ? "会话已删除，但列表刷新失败，请先刷新会话列表。" : "批量删除后列表刷新失败，请先刷新会话列表。"
            let detail = recovery == .outcomeUnknown ? "无法确认删除结果，请先刷新会话列表。" : confirmedDetail
            presentDeletionRecovery(recovery, message: detail + deletionSummary + message)
        } else if wasArchiving {
            errorMessage =
                archiveConfirmed
                ? "会话已\(archiveAction)，但列表刷新失败：\(message)"
                : "无法确认\(archiveAction)结果，请先刷新会话列表。\(message)"
        }
        refreshRevision += 1
    }

    func resolvedExecutable() -> String? {
        if !preferences.codexExecutablePath.isEmpty {
            return FileManager.default.isExecutableFile(atPath: preferences.codexExecutablePath)
                ? preferences.codexExecutablePath : nil
        }
        let userHome = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = [
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex", userHome + "/.local/bin/codex",
            userHome + "/.npm-global/bin/codex",
        ]
        candidates += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map {
            String($0) + "/codex"
        }
        let nvmRoot = URL(fileURLWithPath: userHome + "/.nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(at: nvmRoot, includingPropertiesForKeys: nil) {
            candidates += versions.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending
            }
            .map { $0.appendingPathComponent("bin/codex").path }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func exportTranscript() {
        guard !isDeletionInteractionLocked else { return }
        guard let session = selectedSession, displayedTranscriptKey?.sessionID == session.id,
            !transcript.messages.isEmpty
        else { return }
        let panel = NSSavePanel()
        panel.title = "导出当前已加载的对话"
        panel.nameFieldStringValue =
            String(session.displayTitle.prefix(60))
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".md"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, !isDeletionInteractionLocked, let url = panel.url else { return }
        var text = "# \(session.displayTitle)\n\n项目：\(session.projectPath)\n\n会话 ID：\(session.id)\n\n"
        if transcript.hasEarlierMessages { text += "> 仅包含当前已加载的消息。\n\n" }
        text += transcript.messages.map { "## \($0.role.label)\n\n\($0.text)" }.joined(separator: "\n\n---\n\n")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            showToast("对话已导出")
        } catch { errorMessage = "导出失败：\(error.localizedDescription)" }
    }

    func exportDiagnostics() {
        guard canExportDiagnostics, let diagnosticLog else { return }
        let panel = NSSavePanel()
        panel.title = "导出诊断日志"
        panel.message = "仅包含运行信息、匿名项目统计和布局尺寸，不包含项目名称、路径或对话内容。"
        panel.nameFieldStringValue = "SessioX-diagnostics.jsonl"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, canExportDiagnostics, let destination = panel.url else { return }
        isExportingDiagnostics = true
        diagnosticLog.record("diagnostic.export_requested")
        Task {
            defer { isExportingDiagnostics = false }
            do {
                try await diagnosticLog.exportSnapshot(to: destination)
                if !isDeletionInteractionLocked { showToast("诊断日志已导出") }
            } catch {
                diagnosticLog.record("diagnostic.export_failure", fields: Self.diagnosticErrorFields(error))
                if !isDeletionInteractionLocked { errorMessage = "诊断日志导出失败，请重新选择保存位置。" }
            }
        }
    }

    private func launch(
        projectPath: String, sessionID: String? = nil, terminal: TerminalApplication? = nil, shellOnly: Bool = false
    ) {
        guard !isDemo else {
            showToast("演示模式不启动真实会话")
            return
        }
        guard !isLaunching, !isMutatingSession else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: projectPath, isDirectory: &isDirectory), isDirectory.boolValue
        else {
            errorMessage = "项目文件夹已不存在：\(projectPath)。请先恢复原目录，再继续会话。"
            return
        }
        let selectedTerminal = terminal ?? preferences.terminal
        guard
            let applicationURL = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: selectedTerminal.bundleIdentifier)
        else {
            errorMessage = "没有找到 \(selectedTerminal.name)。请先安装它，或在设置中选择其他终端。"
            return
        }
        let executable = resolvedExecutable()
        guard shellOnly || executable != nil else {
            errorMessage = "没有找到 Codex CLI。请先安装 Codex，或在设置中选择 codex 可执行文件。"
            return
        }
        if selectedTerminal == .ghostty {
            let surface = TerminalCommand.ghosttyConfiguration(
                executable: shellOnly ? nil : executable, projectPath: projectPath,
                codexHome: codexHome.path, sessionID: sessionID,
                inheritedPath: ProcessInfo.processInfo.environment["PATH"] ?? ""
            )
            isLaunching = true
            Task {
                defer { isLaunching = false }
                do {
                    let application = try await ghosttyApplication(at: applicationURL)
                    let identifier = application.processIdentifier
                    let destination = try await Task.detached(priority: .userInitiated) {
                        try GhosttyAutomation(processIdentifier: identifier).open(surface)
                    }.value
                    application.activate(options: [])
                    showToast(destination == .tab ? "已在 Ghostty 原窗口打开新标签页" : "已在 Ghostty 新窗口打开")
                } catch { errorMessage = error.localizedDescription }
            }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let completion: @Sendable (NSRunningApplication?, Error?) -> Void = { [weak self] _, error in
            Task { @MainActor in
                self?.isLaunching = false
                if let error {
                    self?.errorMessage = "\(selectedTerminal.name) 打开失败：\(error.localizedDescription)"
                } else {
                    self?.showToast("已打开 \(selectedTerminal.name)")
                }
            }
        }
        do {
            let directory = preferencesFile.url.deletingLastPathComponent().appendingPathComponent(
                "Launchers", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let scriptURL = directory.appendingPathComponent(UUID().uuidString + ".command")
            let command =
                shellOnly
                ? "cd -- " + TerminalCommand.quote(projectPath) + " && exec /bin/zsh -l"
                : TerminalCommand.build(
                    executable: executable!, projectPath: projectPath, codexHome: codexHome.path, sessionID: sessionID)
            let path = TerminalCommand.environmentPath(
                executable: executable, inheritedPath: ProcessInfo.processInfo.environment["PATH"] ?? "")
            let environment = "export PATH=" + TerminalCommand.quote(path) + "\n"
            let script = TerminalCommand.script(command: environment + command, selfPath: scriptURL.path)
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            isLaunching = true
            NSWorkspace.shared.open([scriptURL], withApplicationAt: applicationURL, configuration: configuration) {
                application, error in
                if error != nil { try? FileManager.default.removeItem(at: scriptURL) }
                completion(application, error)
            }
        } catch { errorMessage = "启动失败：\(error.localizedDescription)" }
    }

    private func ghosttyApplication(at url: URL) async throws -> NSRunningApplication {
        let applications = NSRunningApplication.runningApplications(
            withBundleIdentifier: TerminalApplication.ghostty.bundleIdentifier
        )
        .filter { !$0.isTerminated }
        if let application = applications.first(where: \.isActive) ?? applications.first {
            return application
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.arguments = ["--initial-window=false"]
        return try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { application, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let application {
                    continuation.resume(returning: application)
                } else {
                    continuation.resume(throwing: GhosttyAutomationFailure(number: -600, detail: "Ghostty 未启动。"))
                }
            }
        }
    }

    private func savePreferences() {
        guard !isDemo else { return }
        do { try preferencesFile.save(preferences) } catch { errorMessage = "设置无法保存：\(error.localizedDescription)" }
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
