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

    func testDeleteOrphanLegacySessionCleansRowsAndArchiveWithoutRunner() async throws {
        let fixture = try OpenCodeFixture(schema: .legacy)
        defer { fixture.remove() }
        let missingProject = fixture.root.appendingPathComponent("removed-legacy-project", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingProject.path))
        try fixture.insertSession(
            id: "orphan-legacy-session", title: "Orphan legacy session", schema: .legacy,
            directory: missingProject.path)
        try fixture.insertMessage(
            id: "orphan-legacy-message", sessionID: "orphan-legacy-session", sequence: 1,
            role: "user", schema: .legacy)
        try fixture.insertPart(
            id: "orphan-legacy-part", messageID: "orphan-legacy-message",
            sessionID: "orphan-legacy-session", ordinal: 0, type: "text", text: "Legacy body",
            schema: .legacy)
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })
        let session = fixture.session(id: "orphan-legacy-session", projectPath: missingProject.path)
        try await provider.archiveSession(session)
        let sidecarDirectory = fixture.databaseURL.deletingLastPathComponent()
            .appendingPathComponent("storage/session_diff", isDirectory: true)
        try FileManager.default.createDirectory(at: sidecarDirectory, withIntermediateDirectories: true)
        let targetSidecar = sidecarDirectory.appendingPathComponent("orphan-legacy-session.json")
        let unrelatedSidecar = sidecarDirectory.appendingPathComponent("unrelated-session.json")
        try Data("target".utf8).write(to: targetSidecar)
        try Data("unrelated".utf8).write(to: unrelatedSidecar)
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetSidecar.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedSidecar.path))

        try await provider.deleteSession(session)

        let commands = await runner.commands()
        XCTAssertTrue(
            commands.isEmpty, "A legacy session with a missing project directory must not invoke CLI delete")
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session", id: "orphan-legacy-session"), 0)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "message", id: "orphan-legacy-message"), 0)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "part", id: "orphan-legacy-part"), 0)
        let snapshot = try await fixture.provider().loadSessions(showSubagents: true)
        XCTAssertFalse(snapshot.sessions.contains { $0.id == "orphan-legacy-session" })
        let metadataData = try Data(contentsOf: fixture.archiveMetadataURL)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: metadataData) as? [String: Any])
        let overrides = try XCTUnwrap(metadata["overrides"] as? [[String: Any]])
        XCTAssertTrue(overrides.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetSidecar.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedSidecar.path))
    }

    func testDeleteOrphanLegacyOnlyRemovesSameProjectDescendantsAndPreservesOtherData() async throws {
        let fixture = try OpenCodeFixture(schema: .both)
        defer { fixture.remove() }
        let missingProject = fixture.root.appendingPathComponent("removed-project").path
        let otherProject = fixture.root.appendingPathComponent("other-removed-project").path
        let removedIDs = ["parent", "child", "grandchild"]
        let retainedIDs = ["sibling", "foreign-child", "v2-child", "v2-child-descendant"]
        for (id, parentID, directory) in [
            ("parent", nil as String?, missingProject),
            ("child", "parent", missingProject),
            ("grandchild", "child", missingProject),
            ("sibling", nil, missingProject),
            ("foreign-child", "parent", otherProject),
            ("v2-child", "parent", missingProject),
            ("v2-child-descendant", "v2-child", missingProject),
        ] {
            try fixture.insertSession(
                id: id, title: id, parentID: parentID, schema: .legacy, directory: directory)
            try fixture.insertLegacyPayload(sessionID: id)
        }
        for id in ["v2-child", "v2-only"] {
            try fixture.insertSession(
                id: id, title: id, parentID: "parent", schema: .current, directory: missingProject)
            try fixture.insertMessage(
                id: id + "-v2-message", sessionID: id, sequence: 1, role: "user", schema: .current)
            try fixture.insertPart(
                id: id + "-v2-part", messageID: id + "-v2-message", sessionID: id,
                ordinal: 0, type: "text", text: "Preserved v2 body", schema: .current)
        }
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })
        for id in removedIDs + retainedIDs {
            try await provider.archiveSession(
                fixture.session(id: id, projectPath: id == "foreign-child" ? otherProject : missingProject))
        }

        try await provider.deleteSession(fixture.session(id: "parent", projectPath: missingProject))

        let commands = await runner.commands()
        XCTAssertTrue(commands.isEmpty)
        for id in removedIDs + retainedIDs {
            let expectedCount = removedIDs.contains(id) ? 0 : 1
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session", id: id), expectedCount, id)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "message", id: id + "-message"), expectedCount, id)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "part", id: id + "-part"), expectedCount, id)
            XCTAssertEqual(
                try fixture.rowCount(inLegacyTable: "todo", id: id, column: "session_id"), expectedCount, id)
            XCTAssertEqual(
                try fixture.rowCount(inLegacyTable: "session_share", id: id, column: "session_id"), expectedCount, id)
        }
        for id in ["v2-child", "v2-only"] {
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session_v2", id: id), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session_message", id: id + "-v2-message"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session_part", id: id + "-v2-part"), 1)
        }
        let snapshot = try await fixture.provider().loadSessions(showSubagents: true)
        XCTAssertEqual(Set(snapshot.sessions.map(\.id)), Set(retainedIDs + ["v2-only"]))
        XCTAssertTrue(snapshot.sessions.filter { retainedIDs.contains($0.id) }.allSatisfy(\.isArchived))
        let metadata = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture.archiveMetadataURL)) as? [String: Any])
        let overrides = try XCTUnwrap(metadata["overrides"] as? [[String: Any]])
        XCTAssertEqual(overrides.count, retainedIDs.count)
    }

    func testDeleteOrphanLegacyWithSameIDInV2UsesCLIAndPreservesBothSchemas() async throws {
        // Also cover a v2 row omitted by the tolerant reader: its raw ID still protects the legacy row.
        for invalidV2Directory in [false, true] {
            let fixture = try OpenCodeFixture(schema: .both)
            defer { fixture.remove() }
            let missingProject = fixture.root.appendingPathComponent("removed-project").path
            try fixture.insertSession(
                id: "same-id", title: "Legacy", schema: .legacy, directory: missingProject)
            try fixture.insertLegacyPayload(sessionID: "same-id")
            try fixture.insertSession(
                id: "same-id", title: "Current", schema: .current,
                directory: invalidV2Directory ? "invalid-relative-directory" : missingProject)
            try fixture.insertMessage(
                id: "v2-message", sessionID: "same-id", sequence: 1, role: "user", schema: .current)
            try fixture.insertPart(
                id: "v2-part", messageID: "v2-message", sessionID: "same-id",
                ordinal: 0, type: "text", text: "Preserved", schema: .current)
            let runner = OpenCodeDeleteRunner()
            let provider = fixture.provider(deleteRunner: { await runner.record($0) })

            try await provider.deleteSession(fixture.session(id: "same-id", projectPath: missingProject))

            let commands = await runner.commands()
            XCTAssertEqual(commands.count, 1)
            XCTAssertEqual(commands.first?.arguments, ["session", "delete", "same-id"])
            for table in ["session", "session_v2"] {
                XCTAssertEqual(try fixture.rowCount(inLegacyTable: table, id: "same-id"), 1)
            }
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "message", id: "same-id-message"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "part", id: "same-id-part"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "todo", id: "same-id", column: "session_id"), 1)
            XCTAssertEqual(
                try fixture.rowCount(inLegacyTable: "session_share", id: "same-id", column: "session_id"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session_message", id: "v2-message"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session_part", id: "v2-part"), 1)
        }
    }

    func testDeleteOrphanLegacyRollsBackAllRowsAndLeavesMetadataAndSidecarsOnFailure() async throws {
        let fixture = try OpenCodeFixture(schema: .legacy)
        defer { fixture.remove() }
        let missingProject = fixture.root.appendingPathComponent("removed-project").path
        for (id, parentID) in [("a-parent", nil as String?), ("z-child", "a-parent")] {
            try fixture.insertSession(
                id: id, title: id, parentID: parentID, schema: .legacy, directory: missingProject)
            try fixture.insertLegacyPayload(sessionID: id)
        }
        // The parent and both sessions' payloads have been deleted before this aborts.
        try fixture.executeSQL(
            """
            CREATE TRIGGER fail_child_delete BEFORE DELETE ON session
            WHEN OLD.id = 'z-child'
            BEGIN SELECT RAISE(ABORT, 'fixture rollback failure'); END;
            """)
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })
        let sidecarDirectory = fixture.root.appendingPathComponent("storage/session_diff", isDirectory: true)
        try FileManager.default.createDirectory(at: sidecarDirectory, withIntermediateDirectories: true)
        for id in ["a-parent", "z-child"] {
            try await provider.archiveSession(fixture.session(id: id, projectPath: missingProject))
            try Data(id.utf8).write(to: sidecarDirectory.appendingPathComponent(id + ".json"))
        }
        let metadataBefore = try Data(contentsOf: fixture.archiveMetadataURL)

        do {
            try await provider.deleteSession(fixture.session(id: "a-parent", projectPath: missingProject))
            XCTFail("The database trigger must fail the local deletion")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("fixture rollback failure"))
        }

        let commands = await runner.commands()
        XCTAssertTrue(commands.isEmpty)
        for id in ["a-parent", "z-child"] {
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session", id: id), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "message", id: id + "-message"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "part", id: id + "-part"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "todo", id: id, column: "session_id"), 1)
            XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session_share", id: id, column: "session_id"), 1)
            XCTAssertEqual(
                try Data(contentsOf: sidecarDirectory.appendingPathComponent(id + ".json")), Data(id.utf8))
        }
        XCTAssertEqual(try Data(contentsOf: fixture.archiveMetadataURL), metadataBefore)
    }

    func testDeleteOrphanLegacyDoesNotFollowSessionDiffDirectorySymlink() async throws {
        let fixture = try OpenCodeFixture(schema: .legacy)
        defer { fixture.remove() }
        let externalDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenCodeSessionDiffExternal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDirectory) }
        let externalFile = externalDirectory.appendingPathComponent("orphan.json")
        let contents = Data("External file must survive".utf8)
        try contents.write(to: externalFile)
        let storage = fixture.root.appendingPathComponent("storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let symlink = storage.appendingPathComponent("session_diff")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: externalDirectory)
        let missingProject = fixture.root.appendingPathComponent("removed-project").path
        try fixture.insertSession(id: "orphan", title: "Orphan", schema: .legacy, directory: missingProject)
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })
        let session = fixture.session(id: "orphan", projectPath: missingProject)

        do {
            try await provider.deleteSession(session)
            XCTFail("Refusing the symlink must report a cleanup failure")
        } catch {
            // Database deletion commits before sidecar cleanup.
            XCTAssertTrue(error.localizedDescription.contains("清理"))
        }

        let commands = await runner.commands()
        XCTAssertTrue(commands.isEmpty)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session", id: "orphan"), 0)
        XCTAssertEqual(try Data(contentsOf: externalFile), contents)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: symlink.path), externalDirectory.path)

        try FileManager.default.removeItem(at: symlink)
        try FileManager.default.createDirectory(at: symlink, withIntermediateDirectories: true)
        let retrySidecar = symlink.appendingPathComponent("orphan.json")
        try contents.write(to: retrySidecar)

        try await provider.deleteSession(session)

        XCTAssertFalse(FileManager.default.fileExists(atPath: retrySidecar.path))
        XCTAssertEqual(try Data(contentsOf: externalFile), contents)
        let commandsAfterRetry = await runner.commands()
        XCTAssertTrue(commandsAfterRetry.isEmpty)
    }

    func testPendingLegacyCleanupRetryPreservesReusedSessionIDAndSidecars() async throws {
        let fixture = try OpenCodeFixture(schema: .legacy)
        defer { fixture.remove() }
        let externalDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "OpenCodeSessionDiffExternal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDirectory) }
        let externalFile = externalDirectory.appendingPathComponent("orphan.json")
        let externalContents = Data("External file must survive ID reuse".utf8)
        try externalContents.write(to: externalFile)
        let storage = fixture.root.appendingPathComponent("storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let sidecarDirectory = storage.appendingPathComponent("session_diff")
        try FileManager.default.createSymbolicLink(at: sidecarDirectory, withDestinationURL: externalDirectory)
        let missingProject = fixture.root.appendingPathComponent("removed-project").path
        try fixture.insertSession(id: "orphan", title: "Old orphan", schema: .legacy, directory: missingProject)
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })
        let session = fixture.session(id: "orphan", projectPath: missingProject)

        do {
            try await provider.deleteSession(session)
            XCTFail("Refusing the symlink must leave a pending cleanup after database deletion")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("清理"))
        }
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session", id: "orphan"), 0)
        XCTAssertEqual(try Data(contentsOf: externalFile), externalContents)

        try fixture.insertSession(
            id: "orphan", title: "Reused orphan", schema: .legacy, directory: missingProject)
        try fixture.insertLegacyPayload(sessionID: "orphan")
        try FileManager.default.removeItem(at: sidecarDirectory)
        try FileManager.default.createDirectory(at: sidecarDirectory, withIntermediateDirectories: true)
        let newSidecar = sidecarDirectory.appendingPathComponent("orphan.json")
        let newContents = Data("New session sidecar must survive the old cleanup retry".utf8)
        try newContents.write(to: newSidecar)

        try await provider.deleteSession(session)

        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session", id: "orphan"), 1)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "message", id: "orphan-message"), 1)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "part", id: "orphan-part"), 1)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "todo", id: "orphan", column: "session_id"), 1)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session_share", id: "orphan", column: "session_id"), 1)
        let snapshot = try await provider.loadSessions(showSubagents: true)
        let reusedSession = try XCTUnwrap(snapshot.sessions.first { $0.id == session.id })
        XCTAssertEqual(reusedSession.title, "Reused orphan")
        XCTAssertEqual(reusedSession.projectPath, session.projectPath)
        XCTAssertEqual(try Data(contentsOf: newSidecar), newContents)
        XCTAssertEqual(try Data(contentsOf: externalFile), externalContents)
        let commands = await runner.commands()
        XCTAssertTrue(commands.isEmpty)
    }

    func testDeleteLegacySessionWithExistingProjectDirectoryUsesLocalCleanup() async throws {
        let fixture = try OpenCodeFixture(schema: .legacy)
        defer { fixture.remove() }
        try fixture.insertSession(id: "legacy-session", title: "Legacy session", schema: .legacy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.root.path))
        try fixture.insertLegacyPayload(sessionID: "legacy-session")
        let runner = OpenCodeDeleteRunner()
        let provider = fixture.provider(deleteRunner: { await runner.record($0) })

        try await provider.deleteSession(fixture.session(id: "legacy-session"))

        let commands = await runner.commands()
        XCTAssertTrue(commands.isEmpty)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "session", id: "legacy-session"), 0)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "message", id: "legacy-session-message"), 0)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "part", id: "legacy-session-part"), 0)
        XCTAssertEqual(try fixture.rowCount(inLegacyTable: "todo", id: "legacy-session", column: "session_id"), 0)
        XCTAssertEqual(
            try fixture.rowCount(inLegacyTable: "session_share", id: "legacy-session", column: "session_id"), 0)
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
                        id TEXT PRIMARY KEY, session_id TEXT REFERENCES session(id) ON DELETE CASCADE,
                        data TEXT, time_created INTEGER
                    );
                    CREATE TABLE part (
                        id TEXT PRIMARY KEY, session_id TEXT REFERENCES session(id) ON DELETE CASCADE,
                        message_id TEXT REFERENCES message(id) ON DELETE CASCADE, type TEXT, data TEXT
                    );
                    CREATE TABLE todo (
                        session_id TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                        content TEXT NOT NULL, status TEXT NOT NULL, priority TEXT NOT NULL,
                        position INTEGER NOT NULL, PRIMARY KEY (session_id, position)
                    );
                    CREATE TABLE session_share (
                        session_id TEXT PRIMARY KEY REFERENCES session(id) ON DELETE CASCADE,
                        id TEXT NOT NULL, secret TEXT NOT NULL, url TEXT NOT NULL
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

    func insertLegacyPayload(sessionID: String) throws {
        try insertMessage(
            id: sessionID + "-message", sessionID: sessionID, sequence: 1, role: "user", schema: .legacy)
        try insertPart(
            id: sessionID + "-part", messageID: sessionID + "-message", sessionID: sessionID,
            ordinal: 0, type: "text", text: "Legacy body", schema: .legacy)
        try executeSQL(
            """
            INSERT INTO todo (session_id, content, status, priority, position)
            VALUES ('\(sessionID)', 'Fixture task', 'pending', 'medium', 0);
            INSERT INTO session_share (session_id, id, secret, url)
            VALUES ('\(sessionID)', 'share-\(sessionID)', 'fixture-secret', 'https://example.invalid/share');
            """)
    }

    func executeSQL(_ sql: String) throws {
        try withDatabase { try Self.execute(sql, on: $0) }
    }

    func rowCount(inLegacyTable table: String, id: String, column: String = "id") throws -> Int {
        guard
            [
                "session", "message", "part", "todo", "session_share",
                "session_v2", "session_message", "session_part",
            ].contains(table),
            ["id", "session_id"].contains(column)
        else {
            throw AgentSessionFailure(message: "Unknown fixture table or column: \(table).\(column)")
        }
        var count = 0
        try withDatabase { database in
            var statement: OpaquePointer?
            let sql = "SELECT COUNT(*) FROM \(table) WHERE \(column) = ?"
            let prepareResult = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
            guard prepareResult == SQLITE_OK, let statement else {
                throw AgentSessionFailure(message: String(cString: sqlite3_errmsg(database)))
            }
            defer { sqlite3_finalize(statement) }
            let bindResult = id.withCString { pointer in
                sqlite3_bind_text(statement, 1, pointer, -1, Self.transient)
            }
            guard bindResult == SQLITE_OK else {
                throw AgentSessionFailure(message: String(cString: sqlite3_errmsg(database)))
            }
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw AgentSessionFailure(message: String(cString: sqlite3_errmsg(database)))
            }
            count = Int(sqlite3_column_int64(statement, 0))
        }
        return count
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
        try execute("PRAGMA foreign_keys = ON", on: database)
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

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
