import Foundation
import XCTest

@testable import CodexSessionsCore

final class CopiedCommandTests: XCTestCase {
    func testDefaultCopiedCommandContainsOnlyDirectoryAndCodexResume() {
        let command = TerminalCommand.copiedResumeCommand(projectPath: "/Users/example/项目", sessionID: "session-id")
        XCTAssertEqual(command, "cd '/Users/example/项目' && codex resume 'session-id'")
    }

    func testCustomHomeAddsOnlyItsEnvironmentAssignment() {
        let command = TerminalCommand.copiedResumeCommand(
            projectPath: "/work/project", sessionID: "session-id",
            codexHome: "/data/Codex Home")
        XCTAssertEqual(command, "cd '/work/project' && CODEX_HOME='/data/Codex Home' codex resume 'session-id'")
    }

    func testExplicitExecutableReplacesOnlyCodexCommand() {
        let command = TerminalCommand.copiedResumeCommand(
            projectPath: "/work/project", sessionID: "session-id",
            executable: "/custom/Codex CLI")
        XCTAssertEqual(command, "cd '/work/project' && '/custom/Codex CLI' resume 'session-id'")
    }

    func testCopiedCommandPreservesDirectoryArgumentsAndInheritedOrCustomHome() throws {
        let directory = try makeTemporaryDirectory()
        let project = directory.appendingPathComponent("中文 project's $(printf EXPANDED) `printf EXPANDED`; &\nnext")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        _ = try makeExecutable(in: directory, name: "codex")
        let projectPath = project.resolvingSymlinksInPath().path
        let sessionID = "session's $(printf EXPANDED) `printf EXPANDED`; &\nID"
        let inheritedHome = "/data/inherited Codex Home"
        let customHome = "/data/中文 Codex Home's $(printf EXPANDED) `printf EXPANDED`; &\nnext"
        let homeOverrides: [String?] = [nil, customHome]
        for homeOverride in homeOverrides {
            let command = TerminalCommand.copiedResumeCommand(
                projectPath: projectPath, sessionID: sessionID,
                codexHome: homeOverride)
            let result = try run(command, environment: ["PATH": directory.path, "CODEX_HOME": inheritedHome])
            XCTAssertEqual(result.status, 0)
            XCTAssertEqual(result.values, [projectPath, homeOverride ?? inheritedHome, "resume", sessionID])
        }
    }

    func testFailedDirectoryChangePreventsCodexInvocation() throws {
        let directory = try makeTemporaryDirectory()
        _ = try makeExecutable(in: directory, name: "codex")
        let command = TerminalCommand.copiedResumeCommand(
            projectPath: directory.appendingPathComponent("missing").path,
            sessionID: "session-id")
        let result = try run(command, environment: ["PATH": directory.path])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.values.isEmpty)
    }

    func testExplicitExecutableAndCustomHomePreserveShellSpecialCharacters() throws {
        let directory = try makeTemporaryDirectory()
        let executable = try makeExecutable(in: directory, name: "Codex CLI's $(printf EXPANDED)")
        let projectPath = directory.resolvingSymlinksInPath().path
        let home = "/data/selected history's $(printf EXPANDED)"
        let command = TerminalCommand.copiedResumeCommand(
            projectPath: projectPath, sessionID: "session-id",
            codexHome: home, executable: executable.path)
        let result = try run(command, environment: ["PATH": "/usr/bin:/bin", "CODEX_HOME": "/data/other-history"])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.values, [projectPath, home, "resume", "session-id"])
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "CopiedCommand-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeExecutable(in directory: URL, name: String) throws -> URL {
        let executable = directory.appendingPathComponent(name)
        try "#!/bin/sh\nprintf '%s\\0' \"$PWD\" \"$CODEX_HOME\" \"$@\"\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable
    }

    private func run(_ command: String, environment: [String: String]) throws -> (status: Int32, values: [String]) {
        let child = Process()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/zsh")
        child.arguments = ["-f", "-c", command]
        child.environment = environment
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        let values = data.split(separator: 0, omittingEmptySubsequences: false).dropLast()
            .map { String(decoding: $0, as: UTF8.self) }
        return (child.terminationStatus, values)
    }
}
