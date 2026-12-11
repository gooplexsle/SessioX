import Foundation
import SQLite3
import XCTest

@testable import CodexSessionsCore

final class OpenCodeSessionProviderTests: XCTestCase {
    func testLoadsCurrentAndLegacySessionsPreferringCurrentDuplicateAndFilteringSubagents() async throws {
        let fixture = try OpenCodeFixture(schema: .both)
        defer { fixture.remove() }
        try fixture.insertSession(id: "same", title: "Legacy duplicate", schema: .legacy)
        try fixture.insertSession(id: "same", title: "Current duplicate", schema: .current)
        try fixture.insertSession(id: "legacy-only", title: "Legacy only", schema: .legacy)
        try fixture.insertSession(id: "current-only", title: "Current only", schema: .current)
        try fixture.insertSession(id: "child", title: "Subagent", parentID: "same", schema: .current)
        let provider = fixture.provider()

        let ordinary = try await provider.loadSessions(showSubagents: false)
        XCTAssertEqual(Set(ordinary.sessions.map(\.id)), ["same", "legacy-only", "current-only"])
        XCTAssertEqual(ordinary.sessions.first(where: { $0.id == "same" })?.title, "Current duplicate")
        XCTAssertTrue(ordinary.sessions.allSatisfy { $0.agentID == .openCode })
        XCTAssertFalse(ordinary.sessions.contains { $0.isSubagent })

        let includingSubagents = try await provider.loadSessions(showSubagents: true)
        XCTAssertTrue(includingSubagents.sessions.contains { $0.id == "child" && $0.isSubagent })
    }

    func testCurrentTranscriptUsesMessageSequencePartOrdinalAndLimit() async throws {
        let fixture = try OpenCodeFixture(schema: .current)
        defer { fixture.remove() }
        try fixture.insertSession(id: "session", title: "Transcript", schema: .current)
        try fixture.insertMessage(id: "later", sessionID: "session", sequence: 2, role: "assistant", schema: .current)
        try fixture.insertPart(
            id: "p2", messageID: "later", sessionID: "session", ordinal: 2,
            type: "text", text: "world", schema: .current)
        try fixture.insertPart(
            id: "p1", messageID: "later", sessionID: "session", ordinal: 1,
            type: "text", text: "Hello", schema: .current)
        try fixture.insertMessage(id: "earlier", sessionID: "session", sequence: 1, role: "user", schema: .current)
        try fixture.insertPart(
            id: "p0", messageID: "earlier", sessionID: "session", ordinal: 0,
            type: "text", text: "Question", schema: .current)
        let provider = fixture.provider()
        let session = fixture.session(id: "session")

        let full = try await provider.loadTranscript(for: session, includeTools: false, limit: 10)
        XCTAssertEqual(full.messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(full.messages.map(\.text), ["Question", "Hello\nworld"])

        let limited = try await provider.loadTranscript(for: session, includeTools: false, limit: 1)
        XCTAssertTrue(limited.hasEarlierMessages)
        XCTAssertEqual(limited.messages.map(\.role), [.assistant])
        XCTAssertEqual(limited.messages.map(\.text), ["Hello\nworld"])
    }

    func testLegacyTranscriptUsesPartDataAndRejectsForeignSession() async throws {
        let fixture = try OpenCodeFixture(schema: .legacy)
        defer { fixture.remove() }
        try fixture.insertSession(id: "legacy", title: "Old", schema: .legacy)
        try fixture.insertMessage(id: "message", sessionID: "legacy", sequence: 1, role: "user", schema: .legacy)
        try fixture.insertPart(
            id: "legacy-part-z", messageID: "message", sessionID: "legacy", ordinal: 1,
            type: "text", text: "World", schema: .legacy)
        try fixture.insertPart(
            id: "legacy-part-a", messageID: "message", sessionID: "legacy", ordinal: 0,
            type: "text", text: "Legacy text", schema: .legacy)
        let provider = fixture.provider()

        let transcript = try await provider.loadTranscript(
            for: fixture.session(id: "legacy"), includeTools: false, limit: 10)
        XCTAssertEqual(transcript.messages.map(\.id), ["message-part-legacy-part-a"])
        XCTAssertEqual(transcript.messages.map(\.role), [.user])
        XCTAssertEqual(transcript.messages.map(\.text), ["Legacy text\nWorld"])

        do {
            _ = try await provider.loadTranscript(for: fixture.session(id: "legacy", agentID: .claudeCode))
            XCTFail("Provider should reject a session owned by another agent")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("不属于") || error.localizedDescription.contains("OpenCode"))
        }
    }

    func testNativeAndLocalArchiveOverridesPersistAndCanBeCleared() async throws {
        let fixture = try OpenCodeFixture(schema: .current)
        defer { fixture.remove() }
        try fixture.insertSession(id: "native", title: "Native archive", archived: true, schema: .current)
        try fixture.insertSession(id: "local", title: "Local archive", schema: .current)
        let provider = fixture.provider()

        try await provider.archiveSession(fixture.session(id: "local"))
        let firstSnapshot = try await provider.loadSessions(showSubagents: true)
        XCTAssertEqual(firstSnapshot.sessions.first(where: { $0.id == "native" })?.isArchived, true)
        XCTAssertEqual(firstSnapshot.sessions.first(where: { $0.id == "local" })?.isArchived, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.archiveMetadataURL.path))

        let recreatedProvider = fixture.provider()
        let persisted = try await recreatedProvider.loadSessions(showSubagents: true)
        XCTAssertEqual(persisted.sessions.first(where: { $0.id == "local" })?.isArchived, true)
        try await recreatedProvider.unarchiveSession(fixture.session(id: "local"))
        try await recreatedProvider.unarchiveSession(fixture.session(id: "native"))
        let restored = try await fixture.provider().loadSessions(showSubagents: true)
        XCTAssertEqual(restored.sessions.first(where: { $0.id == "native" })?.isArchived, false)
        XCTAssertEqual(restored.sessions.first(where: { $0.id == "local" })?.isArchived, false)
    }

    func testResumeCommandUsesSessionIDAndProjectDirectory() throws {
        let fixture = try OpenCodeFixture(schema: .current)
        defer { fixture.remove() }
        let projectPath = fixture.root.appendingPathComponent("Project", isDirectory: true).path
        let provider = fixture.provider()
        let session = fixture.session(id: "session-id", projectPath: projectPath)

        let command = try XCTUnwrap(provider.resumeCommand(for: session))
        XCTAssertEqual(command.executable, "opencode")
        XCTAssertTrue(command.arguments.contains("session-id"))
        XCTAssertEqual(command.workingDirectory, session.projectPath)
        XCTAssertNil(provider.resumeCommand(for: fixture.session(id: "foreign", agentID: .codex)))
    }

    func testDeleteUsesInjectedRunnerAndClearsArchiveOverride() async throws {
        let fixture = try OpenCodeFixture(schema: .current)
        defer { fixture.remove() }
        try fixture.insertSession(id: "delete-me", title: "Delete", schema: .current)
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })
        let session = fixture.session(id: "delete-me")
        try await provider.archiveSession(session)

        try await provider.deleteSession(session)

        let commands = await runner.commands()
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands.first?.executable, "opencode")
        XCTAssertTrue(commands.first?.arguments.contains("delete-me") == true)
        let reloaded = try await fixture.provider().loadSessions(showSubagents: true)
        XCTAssertFalse(reloaded.sessions.contains { $0.id == "delete-me" && $0.isArchived })
    }

    func testDeleteUsesExistingWorkingDirectoryWhenProjectDirectoryIsMissing() async throws {
        let fixture = try OpenCodeFixture(schema: .current)
        defer { fixture.remove() }
        let missingProject = fixture.root.appendingPathComponent("removed-project", isDirectory: true)
        try fixture.insertSession(
            id: "missing-project-session", title: "Missing project", schema: .current,
            directory: missingProject.path)
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })
        let session = fixture.session(id: "missing-project-session", projectPath: missingProject.path)

        try await provider.deleteSession(session)

        let commands = await runner.commands()
        let command = try XCTUnwrap(commands.first)
        XCTAssertNotEqual(command.workingDirectory, missingProject.path)
        XCTAssertEqual(command.workingDirectory, FileManager.default.homeDirectoryForCurrentUser.path)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: command.workingDirectory, isDirectory: &isDirectory)
                && isDirectory.boolValue)
    }

    func testDeletingParentClearsArchiveOverridesForItsChildSessions() async throws {
        let fixture = try OpenCodeFixture(schema: .current)
        defer { fixture.remove() }
        try fixture.insertSession(id: "parent", title: "Parent", schema: .current)
        try fixture.insertSession(id: "child", title: "Child", parentID: "parent", schema: .current)
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { command in
            await runner.record(command)
            try fixture.deleteSessions(ids: ["parent", "child"])
        })
        let parent = fixture.session(id: "parent")
        let child = fixture.session(id: "child")
        try await provider.archiveSession(parent)
        try await provider.archiveSession(child)

        try await provider.deleteSession(parent)
        try await provider.deleteSession(child)

        let afterCascade = await runner.commands()
        XCTAssertEqual(afterCascade.count, 1)
        XCTAssertEqual(afterCascade.first?.arguments.last, "parent")

        let cascadeSnapshot = try await fixture.provider().loadSessions(showSubagents: true)
        XCTAssertFalse(cascadeSnapshot.sessions.contains { $0.id == "parent" })
        XCTAssertFalse(cascadeSnapshot.sessions.contains { $0.id == "child" })
        let metadataData = try Data(contentsOf: fixture.archiveMetadataURL)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: metadataData) as? [String: Any])
        let overrides = try XCTUnwrap(metadata["overrides"] as? [[String: Any]])
        XCTAssertTrue(overrides.isEmpty)

        try fixture.insertSession(id: "child", title: "Recreated child", parentID: "parent", schema: .current)
        try await provider.deleteSession(child)
        let afterRecreation = await runner.commands()
        XCTAssertEqual(afterRecreation.count, 2)
        XCTAssertEqual(afterRecreation.last?.arguments.last, "child")

        let snapshot = try await fixture.provider().loadSessions(showSubagents: true)
        XCTAssertNil(snapshot.sessions.first(where: { $0.id == "parent" }))
        XCTAssertNil(snapshot.sessions.first(where: { $0.id == "child" }))
    }

    func testDeleteRunnerFailurePropagatesAndForeignSessionDoesNotInvokeRunner() async throws {
        let fixture = try OpenCodeFixture(schema: .current)
        defer { fixture.remove() }
        try fixture.insertSession(id: "owned", title: "Owned", schema: .current)
        let runner = OpenCodeDeleteRunner(failureMessage: "fixture delete error")
        let provider = fixture.provider(deleteRunner: { command in
            await runner.record(command)
            try await runner.failIfConfigured()
        })

        do {
            try await provider.deleteSession(fixture.session(id: "owned"))
            XCTFail("Runner failure should be propagated")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("fixture delete error"))
        }
        let afterFailedDelete = await runner.commands()
        XCTAssertEqual(afterFailedDelete.count, 1)

        do {
            try await provider.deleteSession(fixture.session(id: "foreign", agentID: .claudeCode))
            XCTFail("Provider should reject a session owned by another agent")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("不属于") || error.localizedDescription.contains("OpenCode"))
        }
        let afterForeignDelete = await runner.commands()
        XCTAssertEqual(afterForeignDelete.count, 1)
    }

    func testMissingDatabaseIsEmptyAndCorruptDatabaseThrows() async throws {
        let fixture = try OpenCodeFixture(schema: .none)
        defer { fixture.remove() }
        let missing = fixture.root.appendingPathComponent("missing.db")
        let missingProvider = OpenCodeSessionProvider(
            databaseURL: missing, archiveMetadataURL: fixture.archiveMetadataURL)
        let missingSnapshot = try await missingProvider.loadSessions(showSubagents: false)
        XCTAssertTrue(missingSnapshot.sessions.isEmpty)

        let corrupt = fixture.root.appendingPathComponent("corrupt.db")
        try Data("not a SQLite database".utf8).write(to: corrupt)
        let corruptProvider = OpenCodeSessionProvider(
            databaseURL: corrupt, archiveMetadataURL: fixture.archiveMetadataURL)
        do {
            _ = try await corruptProvider.loadSessions(showSubagents: false)
            XCTFail("A corrupt database should report a provider error")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }
}

private actor OpenCodeDeleteRunner {
    private var capturedCommands: [AgentResumeCommand] = []
    private let failureMessage: String?

    init(failureMessage: String? = nil) { self.failureMessage = failureMessage }

    func record(_ command: AgentResumeCommand) { capturedCommands.append(command) }
    func commands() -> [AgentResumeCommand] { capturedCommands }

    func failIfConfigured() throws {
        if let failureMessage { throw AgentSessionFailure(message: failureMessage) }
    }
}

private struct OpenCodeFixture {
    enum Schema: Equatable { case none, legacy, current, both }

    let root: URL
    let databaseURL: URL
    let archiveMetadataURL: URL
    private let schema: Schema

    init(schema: Schema) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenCodeSessionProviderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        databaseURL = root.appendingPathComponent("opencode.db")
        archiveMetadataURL = root.appendingPathComponent("archive.json")
        self.schema = schema
        guard schema != .none else { return }
        try Self.withDatabase(at: databaseURL) { database in
            if schema == .legacy || schema == .both {
                try Self.execute(
                    """
                    CREATE TABLE session (
                        id TEXT PRIMARY KEY, project_id TEXT, directory TEXT, title TEXT,
                        time_created INTEGER, time_updated INTEGER, time_archived INTEGER, parent_id TEXT
                    );
                    CREATE TABLE message (
                        id TEXT PRIMARY KEY, session_id TEXT, data TEXT, time_created INTEGER
                    );
                    CREATE TABLE part (
                        id TEXT PRIMARY KEY, session_id TEXT, message_id TEXT, type TEXT, data TEXT
                    );
                    """, on: database)
            }
            if schema == .current || schema == .both {
                try Self.execute(
                    """
                    CREATE TABLE session_v2 (
                        id TEXT PRIMARY KEY, project_id TEXT, directory TEXT, title TEXT,
                        time_created INTEGER, time_updated INTEGER, time_archived INTEGER, parent_id TEXT
                    );
                    CREATE TABLE session_message (
                        id TEXT PRIMARY KEY, session_id TEXT, seq INTEGER, type TEXT,
                        time_created INTEGER, data TEXT
                    );
                    CREATE TABLE session_part (
                        id TEXT PRIMARY KEY, session_id TEXT, message_id TEXT, ordinal INTEGER,
                        type TEXT, data TEXT
                    );
                    """, on: database)
            }
        }
    }

    func provider(deleteRunner: (@Sendable (AgentResumeCommand) async throws -> Void)? = nil) -> OpenCodeSessionProvider
    {
        OpenCodeSessionProvider(
            databaseURL: databaseURL, archiveMetadataURL: archiveMetadataURL, deleteRunner: deleteRunner)
    }

    func session(id: String, projectPath: String? = nil, agentID: AgentID = .openCode) -> SessionRecord {
        SessionRecord(
            id: id, projectPath: projectPath ?? root.path, title: "", createdAt: .distantPast,
            updatedAt: .distantPast, agentID: agentID)
    }

    func insertSession(
        id: String, title: String, archived: Bool = false, parentID: String? = nil, schema: Schema,
        directory: String? = nil
    )
        throws
    {
        let table = schema == .legacy ? "session" : "session_v2"
        let sessionDirectory = directory ?? root.path
        try withDatabase { database in
            try Self.execute(
                """
                INSERT INTO \(table) (id, project_id, directory, title, time_created, time_updated, time_archived, parent_id)
                VALUES ('\(id)', 'project', '\(sessionDirectory)', '\(title)', 1700000000000, 1700000001000,
                    \(archived ? "1700000002000" : "NULL"), \(parentID.map { "'\($0)'" } ?? "NULL"));
                """, on: database)
        }
    }

    func insertMessage(id: String, sessionID: String, sequence: Int, role: String, schema: Schema) throws {
        let table = schema == .legacy ? "message" : "session_message"
        let data =
            schema == .legacy
            ? "{\"role\":\"\(role)\",\"time\":{\"created\":1700000000000}}"
            : "{\"time\":{\"created\":1700000000000}}"
        try withDatabase { database in
            if schema == .legacy {
                try Self.execute(
                    "INSERT INTO \(table) (id, session_id, data, time_created) "
                        + "VALUES ('\(id)', '\(sessionID)', '\(data)', 1700000000000);",
                    on: database)
            } else {
                try Self.execute(
                    "INSERT INTO \(table) (id, session_id, seq, type, time_created, data) "
                        + "VALUES ('\(id)', '\(sessionID)', \(sequence), '\(role)', 1700000000000, '\(data)');",
                    on: database)
            }
        }
    }

    func insertPart(
        id: String, messageID: String, sessionID: String, ordinal: Int, type: String, text: String,
        schema: Schema
    ) throws {
        let table = schema == .legacy ? "part" : "session_part"
        let encodedText = try XCTUnwrap(
            String(data: JSONSerialization.data(withJSONObject: ["type": type, "text": text]), encoding: .utf8))
        try withDatabase { database in
            if schema == .legacy {
                try Self.execute(
                    """
                    INSERT INTO \(table) (id, session_id, message_id, type, data)
                    VALUES ('\(id)', '\(sessionID)', '\(messageID)', '\(type)', '\(encodedText)');
                    """, on: database)
            } else {
                try Self.execute(
                    """
                    INSERT INTO \(table) (id, session_id, message_id, ordinal, type, data)
                    VALUES ('\(id)', '\(sessionID)', '\(messageID)', \(ordinal), '\(type)', '\(encodedText)');
                    """, on: database)
            }
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func deleteSessions(ids: [String]) throws {
        let idsSQL = ids.map { "'\($0)'" }.joined(separator: ",")
        try withDatabase { database in
            try Self.execute("DELETE FROM session_v2 WHERE id IN (\(idsSQL));", on: database)
        }
    }

    private func withDatabase(_ body: (OpaquePointer) throws -> Void) throws {
        try Self.withDatabase(at: databaseURL, body)
    }

    private static func withDatabase(at url: URL, _ body: (OpaquePointer) throws -> Void) throws {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else {
            throw AgentSessionFailure(message: "Unable to create SQLite fixture")
        }
        defer { sqlite3_close(database) }
        try body(database)
    }

    private static func execute(_ sql: String, on database: OpaquePointer) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "SQLite fixture SQL failed"
            sqlite3_free(errorMessage)
            throw AgentSessionFailure(message: message)
        }
    }
}
