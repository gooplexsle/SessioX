import AppKit
import CodexSessionsCore

@MainActor
final class AppDiagnostics {
    private let log: DiagnosticLog?
    private var hasRecordedAppServerResponse = false
    private var projectLayoutSignatures: [String: Set<String>] = [:]

    init(log: DiagnosticLog?) {
        self.log = log
    }

    func recordStartup(appearance: String) {
        guard let log else { return }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
            let architecture = "arm64"
        #elseif arch(x86_64)
            let architecture = "x86_64"
        #else
            let architecture = "other"
        #endif
        log.record(
            "app.startup",
            fields: [
                "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                    ?? "unknown",
                "app_build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                "os_version": "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                "cpu_architecture": architecture,
                "cpu_count": String(ProcessInfo.processInfo.processorCount),
                "appearance_preference": appearance,
                "effective_appearance": NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    ? "dark" : "light",
                "screen_scale": String(Double(NSScreen.main?.backingScaleFactor ?? 0)),
            ])
    }

    func recordConnectionSelection(
        home: URL, configuredHome: String, configuredExecutable: String, executable: String?
    ) {
        guard let log else { return }
        var homeIsDirectory: ObjCBool = false
        let homeExists = FileManager.default.fileExists(atPath: home.path, isDirectory: &homeIsDirectory)
        let homeSource =
            !configuredHome.isEmpty
            ? "settings"
            : ProcessInfo.processInfo.environment["CODEX_HOME"] == nil ? "default" : "environment"
        log.record(
            "connection.selected",
            fields: [
                "home_source": homeSource,
                "home_exists": String(homeExists),
                "home_is_directory": String(homeIsDirectory.boolValue),
                "home_readable": String(FileManager.default.isReadableFile(atPath: home.path)),
                "cli_source": configuredExecutable.isEmpty ? "automatic" : "settings",
                "cli_detected": String(executable != nil),
                "cli_executable": String(executable.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false),
                "cli_name_is_codex": String(
                    executable.map { URL(fileURLWithPath: $0).lastPathComponent == "codex" } ?? false),
            ])
    }

    func resetConnection() {
        hasRecordedAppServerResponse = false
    }

    func recordRefreshStarted(reason: String, showSubagents: Bool) {
        log?.record("session.refresh.start", fields: ["reason": reason, "show_subagents": String(showSubagents)])
    }

    func recordThreadListResult(_ snapshot: SessionSnapshot, hasClient: Bool) {
        guard let log else { return }
        if hasClient, !hasRecordedAppServerResponse {
            hasRecordedAppServerResponse = true
            log.record("appserver.ready", fields: ["evidence": "thread_list_success"])
        }
        log.record(
            "api.thread_list.success",
            fields: [
                "count": String(snapshot.sessions.count),
                "active_count": String(snapshot.sessions.filter { !$0.isArchived }.count),
                "archived_count": String(snapshot.sessions.filter(\.isArchived).count),
                "subagent_count": String(snapshot.sessions.filter(\.isSubagent).count),
                "warning_count": String(snapshot.warnings.count),
            ])
    }

    func recordSessions(
        reason: String, agentID: AgentID, sessions: [SessionRecord], projects: [ProjectRecord],
        hiddenProjectPaths: Set<String>,
        visibleSessionCount: Int
    ) {
        guard let log else { return }
        log.record(
            "session.refresh.success",
            fields: [
                "reason": reason,
                "agent_id": agentID.rawValue,
                "count": String(sessions.count),
                "project_count": String(projects.count),
                "visible_project_count": String(projects.count - hiddenProjectPaths.count),
                "hidden_project_count": String(hiddenProjectPaths.count),
                "archived_count": String(sessions.filter(\.isArchived).count),
                "visible_session_count": String(visibleSessionCount),
                "project_entries_logged": String(min(projects.count, 100)),
            ])
        let groupedSessions = Dictionary(grouping: sessions, by: \.projectPath)
        for project in projects.prefix(100) {
            let records = groupedSessions[project.path] ?? []
            log.record(
                "session.project_summary",
                fields: [
                    "project_token": log.projectToken(for: project.path),
                    "name_length": String(project.name.count),
                    "path_length": String(project.path.count),
                    "active_count": String(records.filter { !$0.isArchived }.count),
                    "archived_count": String(records.filter(\.isArchived).count),
                    "exists": String(project.exists),
                    "hidden": String(hiddenProjectPaths.contains(project.path)),
                ])
        }
    }

    func recordRefreshFailure(_ error: Error, reason: String) {
        var fields = Self.errorFields(error)
        fields["reason"] = reason
        log?.record("session.refresh.failure", fields: fields)
    }

    static func errorFields(_ error: Error) -> [String: String] {
        var fields = ["error_type": String(reflecting: type(of: error))]
        if let code = (error as? AppServerFailure)?.code { fields["rpc_code"] = String(code) }
        return fields
    }

    func recordProjectLayout(project: ProjectRecord, rowSize: CGSize, textSize: CGSize, colorScheme: String) {
        guard let log else { return }
        let token = log.projectToken(for: project.path)
        guard projectLayoutSignatures[token] != nil || projectLayoutSignatures.count < 100 else { return }
        let fields = [
            "project_token": token,
            "name_length": String(project.name.count),
            "path_length": String(project.path.count),
            "row_width": Self.dimension(rowSize.width),
            "row_height": Self.dimension(rowSize.height),
            "text_width": Self.dimension(textSize.width),
            "text_height": Self.dimension(textSize.height),
            "color_scheme": ["light", "dark"].contains(colorScheme) ? colorScheme : "unknown",
        ]
        let signature = fields.keys.sorted().compactMap { fields[$0] }.joined(separator: "|")
        var signatures = projectLayoutSignatures[token] ?? []
        guard signatures.count < 8, signatures.insert(signature).inserted else { return }
        projectLayoutSignatures[token] = signatures
        log.record("sidebar.project_layout", fields: fields)
    }

    private static func dimension(_ value: CGFloat) -> String {
        guard value.isFinite, value >= 0, value <= 1_000_000 else { return "invalid" }
        return String(Int(value.rounded()))
    }
}
