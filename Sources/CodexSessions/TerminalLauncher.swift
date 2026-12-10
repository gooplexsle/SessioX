import AppKit
import CodexSessionsCore

@MainActor
struct TerminalLauncher {
    private let directory: URL

    init(preferencesURL: URL) {
        directory = preferencesURL.deletingLastPathComponent().appendingPathComponent("Launchers", isDirectory: true)
    }

    static func resolvedExecutable(configuredPath: String) -> String? {
        if !configuredPath.isEmpty {
            return FileManager.default.isExecutableFile(atPath: configuredPath) ? configuredPath : nil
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

    func launch(
        projectPath: String, sessionID: String?, terminal: TerminalApplication, shellOnly: Bool,
        configuredExecutable: String, codexHome: URL,
        onStart: @MainActor () -> Void,
        completion: @escaping @MainActor @Sendable (Result<String, Error>) -> Void
    ) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: projectPath, isDirectory: &isDirectory), isDirectory.boolValue
        else {
            throw TerminalLaunchFailure(message: L10n.string("项目文件夹已不存在：%@。请先恢复原目录，再继续会话。", projectPath))
        }
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleIdentifier)
        else {
            throw TerminalLaunchFailure(message: L10n.string("没有找到 %@。请先安装它，或在设置中选择其他终端。", terminal.name))
        }
        let executable = Self.resolvedExecutable(configuredPath: configuredExecutable)
        guard shellOnly || executable != nil else {
            throw TerminalLaunchFailure(message: L10n.string("没有找到 Codex CLI。请先安装 Codex，或在设置中选择 codex 可执行文件。"))
        }
        if terminal == .ghostty {
            let surface = TerminalCommand.ghosttyConfiguration(
                executable: shellOnly ? nil : executable, projectPath: projectPath,
                codexHome: codexHome.path, sessionID: sessionID,
                inheritedPath: ProcessInfo.processInfo.environment["PATH"] ?? ""
            )
            onStart()
            Task {
                do {
                    let application = try await ghosttyApplication(at: applicationURL)
                    let identifier = application.processIdentifier
                    let destination = try await Task.detached(priority: .userInitiated) {
                        try GhosttyAutomation(processIdentifier: identifier).open(surface)
                    }.value
                    application.activate(options: [])
                    completion(
                        .success(L10n.string(destination == .tab ? "已在 Ghostty 原窗口打开新标签页" : "已在 Ghostty 新窗口打开")))
                } catch { completion(.failure(error)) }
            }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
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
            onStart()
            NSWorkspace.shared.open([scriptURL], withApplicationAt: applicationURL, configuration: configuration) {
                _, error in
                if error != nil { try? FileManager.default.removeItem(at: scriptURL) }
                Task { @MainActor in
                    if let error {
                        completion(
                            .failure(
                                TerminalLaunchFailure(
                                    message: L10n.string("%@ 打开失败：%@", terminal.name, error.localizedDescription))))
                    } else {
                        completion(.success(L10n.string("已打开 %@", terminal.name)))
                    }
                }
            }
        } catch {
            throw TerminalLaunchFailure(message: L10n.string("启动失败：%@", error.localizedDescription))
        }
    }

    func launch(
        command: AgentResumeCommand, terminal: TerminalApplication,
        onStart: @MainActor () -> Void,
        completion: @escaping @MainActor @Sendable (Result<String, Error>) -> Void
    ) throws {
        try Self.validateAgentCommand(command)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: command.workingDirectory, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw TerminalLaunchFailure(
                message: L10n.string("项目文件夹已不存在：%@。请先恢复原目录，再继续会话。", command.workingDirectory))
        }
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleIdentifier)
        else {
            throw TerminalLaunchFailure(message: L10n.string("没有找到 %@。请先安装它，或在设置中选择其他终端。", terminal.name))
        }

        let path = Self.agentEnvironmentPath(
            executable: command.executable.contains("/") ? command.executable : nil,
            inheritedPath: ProcessInfo.processInfo.environment["PATH"] ?? "",
            userHome: FileManager.default.homeDirectoryForCurrentUser.path
        )
        if terminal == .ghostty {
            let configuration = try Self.ghosttyConfiguration(for: command, defaultPath: path)
            onStart()
            Task {
                do {
                    let application = try await ghosttyApplication(at: applicationURL)
                    let identifier = application.processIdentifier
                    let destination = try await Task.detached(priority: .userInitiated) {
                        try GhosttyAutomation(processIdentifier: identifier).open(configuration)
                    }.value
                    application.activate(options: [])
                    completion(
                        .success(L10n.string(destination == .tab ? "已在 Ghostty 原窗口打开新标签页" : "已在 Ghostty 新窗口打开")))
                } catch { completion(.failure(error)) }
            }
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let scriptURL = directory.appendingPathComponent(UUID().uuidString + ".command")
            let shellCommand = try Self.shellCommand(for: command)
            let script = Self.agentScript(
                command: "export PATH=" + TerminalCommand.quote(path) + "\n" + shellCommand,
                selfPath: scriptURL.path
            )
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            onStart()
            NSWorkspace.shared.open([scriptURL], withApplicationAt: applicationURL, configuration: configuration) {
                _, error in
                if error != nil { try? FileManager.default.removeItem(at: scriptURL) }
                Task { @MainActor in
                    if let error {
                        completion(
                            .failure(
                                TerminalLaunchFailure(
                                    message: L10n.string("%@ 打开失败：%@", terminal.name, error.localizedDescription))))
                    } else {
                        completion(.success(L10n.string("已打开 %@", terminal.name)))
                    }
                }
            }
        } catch {
            throw TerminalLaunchFailure(message: L10n.string("启动失败：%@", error.localizedDescription))
        }
    }

    static func shellCommand(for command: AgentResumeCommand) throws -> String {
        try validateAgentCommand(command)
        let assignments = command.environment.keys.sorted().map { key in
            TerminalCommand.quote(key + "=" + command.environment[key, default: ""])
        }
        let environment = assignments.isEmpty ? "" : " " + assignments.joined(separator: " ")
        let invocation = ([command.executable] + command.arguments).map(TerminalCommand.quote).joined(separator: " ")
        return "cd -- " + TerminalCommand.quote(command.workingDirectory) + " && /usr/bin/env" + environment
            + " " + invocation
    }

    static func agentEnvironmentPath(executable: String?, inheritedPath: String, userHome: String) -> String {
        let executableDirectory = executable.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        let homeURL = URL(fileURLWithPath: userHome, isDirectory: true)
        let nvmRoot = homeURL.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        let nvmDirectories =
            ((try? FileManager.default.contentsOfDirectory(
                at: nvmRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending
            }
            .map { nvmRoot.path + "/" + $0.lastPathComponent + "/bin" }

        return
            ([
                executableDirectory,
                homeURL.appendingPathComponent(".local/bin", isDirectory: true).path,
                homeURL.appendingPathComponent(".npm-global/bin", isDirectory: true).path,
            ] + nvmDirectories + [
                "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin", inheritedPath,
            ])
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ":")
    }

    static func ghosttyConfiguration(
        for command: AgentResumeCommand, defaultPath: String
    ) throws -> GhosttySurfaceConfiguration {
        try validateAgentCommand(command)
        var environment = command.environment
        if environment["PATH"] == nil { environment["PATH"] = defaultPath }
        let assignments = environment.keys.sorted().map { key in
            key + "=" + environment[key, default: ""]
        }
        let invocation = ([command.executable] + command.arguments).map(TerminalCommand.quote).joined(separator: " ")
        return GhosttySurfaceConfiguration(
            projectPath: command.workingDirectory, command: invocation, environment: assignments)
    }

    static func validateAgentCommand(_ command: AgentResumeCommand) throws {
        guard !command.workingDirectory.isEmpty, !command.workingDirectory.utf8.contains(0) else {
            throw TerminalLaunchFailure(message: L10n.string("继续会话缺少有效的项目文件夹。"))
        }
        guard !command.executable.isEmpty, !command.executable.utf8.contains(0),
            command.arguments.allSatisfy({ !$0.utf8.contains(0) }),
            command.environment.allSatisfy({ entry in
                !entry.key.isEmpty && !entry.key.contains("=") && !entry.key.utf8.contains(0)
                    && !entry.value.utf8.contains(0)
            })
        else {
            throw TerminalLaunchFailure(message: L10n.string("继续会话命令包含无效参数。"))
        }
    }

    private static func agentScript(command: String, selfPath: String) -> String {
        "#!/bin/zsh\n/bin/rm -f -- " + TerminalCommand.quote(selfPath) + "\n" + command
            + "\ncommand_status=$?\nif [ \"$command_status\" -ne 0 ]; then\n"
            + "  printf '\\n命令启动失败，请检查上方提示。按回车关闭。\\n'\n"
            + "  read -r reply\nfi\nexit \"$command_status\"\n"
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
                    continuation.resume(
                        throwing: GhosttyAutomationFailure(number: -600, detail: L10n.string("Ghostty 未启动。")))
                }
            }
        }
    }
}

private struct TerminalLaunchFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
