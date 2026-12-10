import Foundation
import XCTest

@testable import CodexSessionsCore

final class ClaudeCodeSessionProviderTests: XCTestCase {
    func testScansOnlyProjectTranscriptFilesAndToleratesMalformedTail() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = "session-1"
        let projectDirectory = fixture.projects.appendingPathComponent("-tmp-claude-project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines() + ["{ broken"])

        let subagents = projectDirectory.appendingPathComponent("subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try fixture.writeTranscript(sessionID: "nested-agent", in: subagents, lines: transcriptLines())
        try fixture.writeTranscript(sessionID: "agent-sidecar", in: projectDirectory, lines: transcriptLines())

        let snapshot = try await ClaudeCodeSessionProvider(configDirectory: fixture.root).loadSessions()
        XCTAssertEqual(snapshot.sessions.count, 1)
        XCTAssertEqual(snapshot.sessions[0].id, sessionID)
        XCTAssertEqual(snapshot.sessions[0].agentID, .claudeCode)
        XCTAssertEqual(snapshot.sessions[0].projectPath, ProjectPath.canonical("/tmp/claude-project"))
        XCTAssertEqual(snapshot.sessions[0].title, "First question")
        XCTAssertEqual(snapshot.sessions[0].preview, "Last question")
        XCTAssertEqual(snapshot.sessions[0].createdAt, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(snapshot.sessions[0].updatedAt, Date(timeIntervalSince1970: 300))
        XCTAssertEqual(snapshot.sessions[0].branch, "feature/claude")
        XCTAssertTrue(snapshot.warnings.contains { $0.contains("无法读取的行") })
    }

    func testTranscriptMapsPlainTextHidesToolPayloadAndAppliesLimit() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = fixture.projects.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        try fixture.writeTranscript(sessionID: "session-1", in: projectDirectory, lines: transcriptLines())
        let session = SessionRecord(
            id: "session-1", projectPath: "/tmp/claude-project", title: "", createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 300), agentID: .claudeCode)
        let provider = ClaudeCodeSessionProvider(configDirectory: fixture.root)

        let withoutTools = try await provider.loadTranscript(for: session, includeTools: false, limit: 2)
        XCTAssertTrue(withoutTools.hasEarlierMessages)
        XCTAssertEqual(withoutTools.messages.map(\.role), [.assistant, .user])
        XCTAssertEqual(withoutTools.messages.map(\.text), ["A short answer.", "Last question"])
        XCTAssertFalse(withoutTools.messages.contains { $0.text.contains("secret-tool-argument") })

        let withTools = try await provider.loadTranscript(for: session, includeTools: true, limit: 20)
        XCTAssertEqual(withTools.messages.map(\.role), [.user, .assistant, .tool, .user])
        XCTAssertEqual(withTools.messages[2].text, "使用工具：Read")
        XCTAssertFalse(withTools.messages[2].text.contains("secret-tool-argument"))
        XCTAssertTrue(withTools.warnings.isEmpty)
    }

    func testResumeCommandAndCapabilitiesMatchClaudeCodeSupport() throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let session = SessionRecord(
            id: "session-1", projectPath: "/tmp/Claude Code's Project", title: "", createdAt: .distantPast,
            updatedAt: .distantPast, agentID: .claudeCode)
        let provider = ClaudeCodeSessionProvider(configDirectory: fixture.root)

        XCTAssertEqual(provider.descriptor.id, .claudeCode)
        XCTAssertTrue(provider.descriptor.capabilities.contains([.readSessions, .viewTranscript, .resume]))
        XCTAssertFalse(provider.descriptor.capabilities.contains(.archive))
        XCTAssertFalse(provider.descriptor.capabilities.contains(.delete))
        XCTAssertFalse(provider.descriptor.capabilities.contains(.toolMessages))
        XCTAssertFalse(provider.descriptor.capabilities.contains(.createSession))
        XCTAssertEqual(provider.resumeCommand(for: session)?.executable, "claude")
        XCTAssertEqual(provider.resumeCommand(for: session)?.arguments, ["--resume", "session-1"])
        XCTAssertEqual(provider.resumeCommand(for: session)?.workingDirectory, session.projectPath)
        XCTAssertEqual(
            provider.resumeCommand(for: session)?.shellCommand,
            #"cd -- '/tmp/Claude Code'"'"'s Project' && 'claude' '--resume' 'session-1'"#)

        let codexSession = SessionRecord(
            id: "codex-session", projectPath: "/tmp/project", title: "", createdAt: .distantPast,
            updatedAt: .distantPast)
        XCTAssertNil(provider.resumeCommand(for: codexSession))
    }

    func testProviderRegistryRejectsDuplicatesAndAllowsMissingProvider() throws {
        let provider = ClaudeCodeSessionProvider(configDirectory: URL(fileURLWithPath: "/tmp/claude-fixture"))
        let registry = try AgentProviderRegistry(providers: [provider])
        XCTAssertEqual(registry.descriptors.map(\.id), [.claudeCode])
        XCTAssertNil(registry.provider(for: .codex))
        XCTAssertNotNil(registry.provider(for: .claudeCode))

        XCTAssertThrowsError(try AgentProviderRegistry(providers: [provider, provider])) { error in
            XCTAssertEqual(error as? AgentProviderRegistryError, .duplicateProvider(.claudeCode))
        }
    }

    func testTranscriptRejectsNonClaudeSessionsAndMissingFiles() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let provider = ClaudeCodeSessionProvider(configDirectory: fixture.root)
        let codexSession = SessionRecord(
            id: "session-1", projectPath: "/tmp/project", title: "", createdAt: .distantPast,
            updatedAt: .distantPast)
        do {
            _ = try await provider.loadTranscript(for: codexSession)
            XCTFail("A provider must reject sessions owned by another agent")
        } catch let error as AgentSessionFailure {
            XCTAssertTrue(error.message.contains("不属于 Claude Code"))
        }

        let missingSession = SessionRecord(
            id: "missing", projectPath: "/tmp/project", title: "", createdAt: .distantPast,
            updatedAt: .distantPast, agentID: .claudeCode)
        do {
            _ = try await provider.loadTranscript(for: missingSession)
            XCTFail("A missing transcript must be reported")
        } catch let error as AgentSessionFailure {
            XCTAssertTrue(error.message.contains("找不到"))
        }
    }

    private func transcriptLines() -> [String] {
        [
            #"{"uuid":"user-1","type":"user","timestamp":"1970-01-01T00:01:40Z","cwd":"/tmp/claude-project","gitBranch":"feature/claude","message":{"role":"user","content":"First question"}}"#,
            #"{"uuid":"assistant-1","type":"assistant","timestamp":"1970-01-01T00:05:00Z","message":{"role":"assistant","model":"claude-test","content":[{"type":"text","text":"A short answer."},{"type":"tool_use","id":"tool-1","name":"Read","input":{"path":"secret-tool-argument"}}]}}"#,
            #"{"uuid":"user-2","type":"user","timestamp":"1970-01-01T00:03:20Z","message":{"role":"user","content":"Last question"}}"#,
            #"{"type":"custom-title","customTitle":"An ignored event","timestamp":"1970-01-01T00:02:30Z"}"#,
            #"{"type":"assistant","isSidechain":true,"timestamp":"1970-01-01T00:07:00Z","message":{"role":"assistant","content":"sidechain"}}"#,
        ]
    }
}

private struct ClaudeFixture {
    let root: URL
    let projects: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeCodeSessionProviderTests-\(UUID().uuidString)", isDirectory: true)
        projects = root.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    }

    func writeTranscript(sessionID: String, in directory: URL, lines: [String]) throws {
        let url = directory.appendingPathComponent(sessionID).appendingPathExtension("jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
