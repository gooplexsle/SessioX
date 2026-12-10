import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class AgentTerminalLauncherTests: XCTestCase {
    @MainActor
    func testShellCommandPreservesWorkingDirectoryEnvironmentAndSpecialArguments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Agent Launcher '安全' \(UUID().uuidString)", isDirectory: true)
        let workingDirectory = root.appendingPathComponent("工作 目录 'one'", isDirectory: true)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let captureURL = root.appendingPathComponent("capture 'data'.bin")
        let executableURL = root.appendingPathComponent("probe executable.sh")
        let executable =
            "#!/bin/sh\n/usr/bin/printf '%s\\000' \"$PWD\" \"$AGENT_TEST_VALUE\" \"$@\" > \"$AGENT_TEST_CAPTURE\"\n"
        try executable.write(to: executableURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executableURL.path)

        let argument = "session 'quoted' ; /usr/bin/touch \(root.appendingPathComponent("injected").path)\n第二行"
        let environmentValue = "value with spaces, 'quotes', $HOME, and ; characters"
        let command = AgentResumeCommand(
            executable: executableURL.path,
            arguments: ["--resume", argument],
            workingDirectory: workingDirectory.path,
            environment: ["AGENT_TEST_VALUE": environmentValue, "AGENT_TEST_CAPTURE": captureURL.path]
        )
        let shellCommand = try TerminalLauncher.shellCommand(for: command)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", shellCommand]
        process.environment = ["PATH": "/usr/bin:/bin"]
        try process.run()
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0)
        let captured = try Data(contentsOf: captureURL)
        let values = captured.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(
            values,
            [workingDirectory.path, environmentValue, "--resume", argument]
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("injected").path))
    }

    @MainActor
    func testGhosttyCommandUsesWorkingDirectoryAndForwardsEnvironment() throws {
        let command = AgentResumeCommand(
            executable: "claude", arguments: ["--resume", "id with spaces 'and quotes'"],
            workingDirectory: "/tmp/project 'directory'", environment: ["CLAUDE_CONFIG_DIR": "/tmp/config 'one'"])

        let configuration = try TerminalLauncher.ghosttyConfiguration(for: command, defaultPath: "/usr/bin:/bin")

        XCTAssertEqual(configuration.projectPath, command.workingDirectory)
        XCTAssertEqual(
            configuration.command,
            ([command.executable] + command.arguments).map(TerminalCommand.quote).joined(separator: " ")
        )
        XCTAssertEqual(
            configuration.environment,
            ["CLAUDE_CONFIG_DIR=/tmp/config 'one'", "PATH=/usr/bin:/bin"]
        )
    }

    @MainActor
    func testAgentEnvironmentPathIncludesUserInstallLocationsAndNewestNVMFirst() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Agent PATH Home \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let nvmVersions = ["v18.20.0", "v20.15.1", "v22.11.0"]
        let directories =
            [".local/bin", ".npm-global/bin"]
            + nvmVersions.map { ".nvm/versions/node/\($0)/bin" }
        for directory in directories {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(directory, isDirectory: true), withIntermediateDirectories: true)
        }

        let path = TerminalLauncher.agentEnvironmentPath(
            executable: "/custom/agent/bin/claude", inheritedPath: "/inherited/bin", userHome: home.path)

        XCTAssertEqual(
            path.split(separator: ":").map(String.init),
            [
                "/custom/agent/bin",
                home.appendingPathComponent(".local/bin").path,
                home.appendingPathComponent(".npm-global/bin").path,
                home.appendingPathComponent(".nvm/versions/node/v22.11.0/bin").path,
                home.appendingPathComponent(".nvm/versions/node/v20.15.1/bin").path,
                home.appendingPathComponent(".nvm/versions/node/v18.20.0/bin").path,
                "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                "/inherited/bin",
            ]
        )
    }

    @MainActor
    func testExplicitGhosttyPathOverridesDefaultAndEmptyWorkingDirectoryIsRejected() throws {
        let explicitPath = "/custom/bin:/usr/bin"
        let command = AgentResumeCommand(
            executable: "claude", arguments: [], workingDirectory: "/tmp/project", environment: ["PATH": explicitPath])

        let configuration = try TerminalLauncher.ghosttyConfiguration(for: command, defaultPath: "/fallback")
        XCTAssertEqual(configuration.environment, ["PATH=\(explicitPath)"])

        let missingDirectory = AgentResumeCommand(executable: "claude", arguments: [], workingDirectory: "")
        XCTAssertThrowsError(try TerminalLauncher.shellCommand(for: missingDirectory))
        XCTAssertThrowsError(try TerminalLauncher.ghosttyConfiguration(for: missingDirectory, defaultPath: "/usr/bin"))
    }

    @MainActor
    func testInvalidEnvironmentAssignmentIsRejected() {
        let command = AgentResumeCommand(
            executable: "claude", arguments: [], workingDirectory: "/tmp", environment: ["BAD=KEY": "value"])

        XCTAssertThrowsError(try TerminalLauncher.shellCommand(for: command))
    }
}
