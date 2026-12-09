import Foundation

public enum TerminalCommand {
    public static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func copiedResumeCommand(
        projectPath: String, sessionID: String,
        codexHome: String? = nil, executable: String? = nil
    ) -> String {
        let environment = codexHome.map { "CODEX_HOME=" + quote($0) + " " } ?? ""
        let command = executable.map(quote) ?? "codex"
        return "cd " + quote(projectPath) + " && " + environment + command + " resume " + quote(sessionID)
    }

    public static func build(executable: String, projectPath: String, codexHome: String, sessionID: String? = nil)
        -> String
    {
        let arguments = sessionID.map { " resume " + quote($0) } ?? ""
        return "cd -- " + quote(projectPath) + " && CODEX_HOME=" + quote(codexHome)
            + " " + quote(executable) + arguments + " --cd " + quote(projectPath)
    }

    public static func environmentPath(executable: String?, inheritedPath: String) -> String {
        let executableDirectory = executable.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        return
            ([
                executableDirectory, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                inheritedPath,
            ]
            .compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: ":")
    }

    public static func ghosttyConfiguration(
        executable: String?, projectPath: String, codexHome: String,
        sessionID: String? = nil, inheritedPath: String = ""
    ) -> GhosttySurfaceConfiguration {
        guard let executable else { return GhosttySurfaceConfiguration(projectPath: projectPath) }
        var arguments = [executable]
        if let sessionID { arguments += ["resume", sessionID] }
        arguments += ["--cd", projectPath]
        return GhosttySurfaceConfiguration(
            projectPath: projectPath,
            command: arguments.map(quote).joined(separator: " "),
            environment: [
                "CODEX_HOME=" + codexHome,
                "PATH=" + environmentPath(executable: executable, inheritedPath: inheritedPath),
            ]
        )
    }

    public static func script(command: String, selfPath: String) -> String {
        "#!/bin/zsh\n/bin/rm -f -- " + quote(selfPath) + "\n" + command
            + "\ncommand_status=$?\nif [ \"$command_status\" -ne 0 ]; then\n  printf '\\nCodex 启动失败，请检查上方提示。按回车关闭。\\n'\n  read -r reply\nfi\nexit \"$command_status\"\n"
    }
}
