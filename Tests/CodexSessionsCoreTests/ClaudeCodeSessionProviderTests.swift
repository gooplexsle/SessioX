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

    func testSummaryCacheReparsesChangedFilesAndFindsAddedAndRemovedFiles() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: "session-1", in: projectDirectory, lines: transcriptLines())
        let provider = fixture.provider()

        let initial = try await provider.loadSessions()
        XCTAssertEqual(initial.sessions.map(\.id), ["session-1"])
        XCTAssertTrue(initial.warnings.isEmpty)

        // A changed fingerprint must force the cached summary to be parsed again.
        let transcriptURL = projectDirectory.appendingPathComponent("session-1.jsonl")
        let handle = try FileHandle(forWritingTo: transcriptURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{ broken\n".utf8))
        let changed = try await provider.loadSessions()
        XCTAssertEqual(changed.sessions.map(\.id), ["session-1"])
        XCTAssertTrue(changed.warnings.contains { $0.contains("无法读取的行") })

        // Directory enumeration remains active even when existing files are cached.
        try fixture.writeTranscript(sessionID: "session-2", in: projectDirectory, lines: transcriptLines())
        let added = try await provider.loadSessions()
        XCTAssertEqual(Set(added.sessions.map(\.id)), ["session-1", "session-2"])

        try FileManager.default.removeItem(at: transcriptURL)
        let removed = try await provider.loadSessions()
        XCTAssertEqual(removed.sessions.map(\.id), ["session-2"])
    }

    func testMissingProjectsDirectoryClearsCacheBeforeItReappears() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: "session-1", in: projectDirectory, lines: transcriptLines())
        let transcriptURL = projectDirectory.appendingPathComponent("session-1.jsonl")
        let originalData = try Data(contentsOf: transcriptURL)
        let originalValues = try transcriptURL.resourceValues(forKeys: [.fileResourceIdentifierKey])
        let originalResourceIdentifier = try XCTUnwrap(originalValues.fileResourceIdentifier as? Data)
        let originalDate = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: transcriptURL.path)[.modificationDate] as? Date)
        let provider = fixture.provider()

        _ = try await provider.loadSessions()
        let hiddenProjects = fixture.root.appendingPathComponent("projects-hidden", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.projects, to: hiddenProjects)
        let missingProjectsSnapshot = try await provider.loadSessions()
        XCTAssertTrue(missingProjectsSnapshot.sessions.isEmpty)

        // Keep the same file identity, length, and timestamp while changing its
        // title. The missing directory refresh must have discarded the summary.
        let hiddenTranscript = hiddenProjects.appendingPathComponent("-tmp-claude-project", isDirectory: true)
            .appendingPathComponent("session-1.jsonl")
        let updatedLines = transcriptLines().map {
            $0.replacingOccurrences(of: "First question", with: "Other question")
        }
        let updatedData = Data((updatedLines.joined(separator: "\n") + "\n").utf8)
        XCTAssertEqual(updatedData.count, originalData.count)
        let handle = try FileHandle(forWritingTo: hiddenTranscript)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: updatedData)
        try handle.close()
        let updatedValues = try hiddenTranscript.resourceValues(forKeys: [.fileResourceIdentifierKey])
        XCTAssertEqual(updatedValues.fileResourceIdentifier as? Data, originalResourceIdentifier)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: hiddenTranscript.path)
        try FileManager.default.moveItem(at: hiddenProjects, to: fixture.projects)

        let restored = try await provider.loadSessions()
        XCTAssertEqual(restored.sessions.first?.title, "Other question")
    }

    func testDeleteMetadataWriteFailureDoesNotLeaveCachedSummary() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = "session-1"
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let transcriptURL = projectDirectory.appendingPathComponent("\(sessionID).jsonl")
        let originalDate = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: transcriptURL.path)[.modificationDate] as? Date)
        let blockedParent = fixture.root.appendingPathComponent("blocked")
        try Data("not a directory".utf8).write(to: blockedParent)
        let trashDirectory = fixture.trashDirectory
        let provider = ClaudeCodeSessionProvider(
            configDirectory: fixture.root,
            archiveMetadataURL: blockedParent.appendingPathComponent("ClaudeCodeArchive.json"),
            trashItem: { source in
                try FileManager.default.moveItem(
                    at: source,
                    to: trashDirectory.appendingPathComponent(source.lastPathComponent))
            })

        _ = try await provider.loadSessions()
        do {
            try await provider.deleteSession(fixture.session(sessionID: sessionID))
            XCTFail("Metadata persistence should fail after the transcript has been trashed")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("归档状态失败"))
        }

        let replacementLines = transcriptLines().map {
            $0.replacingOccurrences(of: "First question", with: "Other question")
        }
        try (replacementLines.joined(separator: "\n") + "\n").write(
            to: transcriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: transcriptURL.path)
        let refreshed = try await provider.loadSessions()
        XCTAssertEqual(refreshed.sessions.first?.title, "Other question")
    }

    func testTrashFailureInvalidatesSummaryWhenOutcomeMayBeUnknown() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = "session-1"
        let projectDirectory = try fixture.createProjectDirectory()
        let lines = transcriptLines()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: lines)
        let transcriptURL = projectDirectory.appendingPathComponent("\(sessionID).jsonl")
        let originalDate = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: transcriptURL.path)[.modificationDate] as? Date)
        let provider = ClaudeCodeSessionProvider(
            configDirectory: fixture.root,
            archiveMetadataURL: fixture.archiveMetadataURL,
            trashItem: { _ in throw CocoaError(.fileWriteUnknown) })

        _ = try await provider.loadSessions()
        do {
            try await provider.deleteSession(fixture.session(sessionID: sessionID))
            XCTFail("Trash failure should be reported")
        } catch {
            // The Trash API may have partially completed the operation.
        }

        // Preserve the inode, byte count, and timestamp to ensure the cache was
        // explicitly invalidated after the uncertain Trash result.
        let replacementLines = lines.map { $0.replacingOccurrences(of: "First question", with: "Other question") }
        let replacementData = Data((replacementLines.joined(separator: "\n") + "\n").utf8)
        let handle = try FileHandle(forWritingTo: transcriptURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: replacementData)
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: transcriptURL.path)
        let refreshed = try await provider.loadSessions()
        XCTAssertEqual(refreshed.sessions.first?.title, "Other question")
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
        XCTAssertTrue(provider.descriptor.capabilities.contains([.archive, .delete]))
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

    func testArchiveAndUnarchivePersistAcrossProviderRecreation() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = UUID().uuidString.lowercased()
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let session = fixture.session(sessionID: sessionID)

        let firstProvider = fixture.provider()
        try await firstProvider.archiveSession(session)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.archiveMetadataURL.path))
        let archivedSnapshot = try await firstProvider.loadSessions()
        XCTAssertEqual(archivedSnapshot.sessions.first(where: { $0.id == sessionID })?.isArchived, true)

        let recreatedProvider = fixture.provider()
        let recreatedSnapshot = try await recreatedProvider.loadSessions()
        XCTAssertEqual(recreatedSnapshot.sessions.first(where: { $0.id == sessionID })?.isArchived, true)

        try await recreatedProvider.unarchiveSession(session)
        let unarchivedSnapshot = try await fixture.provider().loadSessions()
        XCTAssertEqual(unarchivedSnapshot.sessions.first(where: { $0.id == sessionID })?.isArchived, false)
    }

    func testDeleteTrashesOnlySelectedTranscriptAndRecognizedSessionSidecars() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = UUID().uuidString.lowercased()
        let otherSessionID = UUID().uuidString.lowercased()
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        try fixture.writeTranscript(sessionID: otherSessionID, in: projectDirectory, lines: transcriptLines())

        let sidecarDirectory =
            projectDirectory
            .appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: sidecarDirectory, withIntermediateDirectories: true)
        try fixture.writeTranscript(
            sessionID: "agent-\(UUID().uuidString.lowercased())", in: sidecarDirectory, lines: transcriptLines())

        // This sidecar-shaped file belongs to a different agent/session and must remain untouched.
        let unrelatedAgentFile = projectDirectory.appendingPathComponent("agent-unrelated.jsonl")
        try Data("unrelated".utf8).write(to: unrelatedAgentFile)
        let unrelatedSessionFile = projectDirectory.appendingPathComponent("\(otherSessionID).jsonl")
        let selectedTranscript = projectDirectory.appendingPathComponent("\(sessionID).jsonl")
        let selectedSidecars = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)

        try await fixture.provider().deleteSession(fixture.session(sessionID: sessionID))

        XCTAssertFalse(FileManager.default.fileExists(atPath: selectedTranscript.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: selectedSidecars.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedSessionFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedAgentFile.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: fixture.trashDirectory.appendingPathComponent(sessionID, isDirectory: true).path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: fixture.trashDirectory.appendingPathComponent("\(sessionID).jsonl").path))
        let trashedItems = try FileManager.default.contentsOfDirectory(
            at: fixture.trashDirectory, includingPropertiesForKeys: nil)
        XCTAssertEqual(Set(trashedItems.map(\.lastPathComponent)), [sessionID, "\(sessionID).jsonl"])
    }

    func testDeleteFirstTrashFailureIsOutcomeUnknownAndLeavesAssetsInPlace() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = UUID().uuidString.lowercased()
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let transcriptURL = fixture.transcriptURL(sessionID: sessionID)
        let sidecarDirectory = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
        let subagentsDirectory = sidecarDirectory.appendingPathComponent("subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagentsDirectory, withIntermediateDirectories: true)
        try fixture.writeTranscript(
            sessionID: "agent-\(UUID().uuidString.lowercased())", in: subagentsDirectory, lines: transcriptLines())

        let provider = ClaudeCodeSessionProvider(
            configDirectory: fixture.root,
            archiveMetadataURL: fixture.archiveMetadataURL,
            trashItem: { _ in throw CocoaError(.fileWriteUnknown) })

        do {
            try await provider.deleteSession(fixture.session(sessionID: sessionID))
            XCTFail("A Trash failure must be reported as an outcome-unknown error")
        } catch {
            XCTAssertFalse(error is AgentSessionFailure, "Trash errors must not be classified as unchanged failures")
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: transcriptURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecarDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: subagentsDirectory.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)
    }

    func testDeleteRejectsNonClaudeAndMismatchedProjectWithoutMovingFiles() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = UUID().uuidString.lowercased()
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let transcriptURL = projectDirectory.appendingPathComponent("\(sessionID).jsonl")
        let provider = fixture.provider()

        let codexSession = SessionRecord(
            id: sessionID, projectPath: "/tmp/claude-project", title: "", createdAt: .distantPast,
            updatedAt: .distantPast)
        await assertProviderRejects { try await provider.deleteSession(codexSession) }

        await assertProviderRejects {
            try await provider.deleteSession(fixture.session(sessionID: sessionID, projectPath: "/tmp/other-project"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: transcriptURL.path))
    }

    func testDeleteRejectsSymlinkedSessionDirectoryAndUnknownSidecarContents() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = UUID().uuidString.lowercased()
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let sessionDirectory = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
        let protectedDirectory = fixture.root.appendingPathComponent("protected", isDirectory: true)
        try FileManager.default.createDirectory(at: protectedDirectory, withIntermediateDirectories: true)
        let protectedFile = protectedDirectory.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: protectedFile)
        try FileManager.default.createSymbolicLink(at: sessionDirectory, withDestinationURL: protectedDirectory)

        let provider = fixture.provider()
        await assertProviderRejects { try await provider.deleteSession(fixture.session(sessionID: sessionID)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedFile.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)
        try FileManager.default.removeItem(at: sessionDirectory)

        let unknownSessionDirectory = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.createDirectory(at: unknownSessionDirectory, withIntermediateDirectories: true)
        let unknownContents = unknownSessionDirectory.appendingPathComponent("unrecognized-data.bin")
        try Data("keep".utf8).write(to: unknownContents)
        await assertProviderRejects { try await provider.deleteSession(fixture.session(sessionID: sessionID)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownContents.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: sessionID).path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)
    }

    func testDeleteRejectsUnknownOrSymlinkedSidecarFilesWithoutMovingSession() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = UUID().uuidString.lowercased()
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let subagentsDirectory = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: subagentsDirectory, withIntermediateDirectories: true)
        let unknownSidecar = subagentsDirectory.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: unknownSidecar)

        let provider = fixture.provider()
        await assertProviderRejects { try await provider.deleteSession(fixture.session(sessionID: sessionID)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownSidecar.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)

        try FileManager.default.removeItem(at: unknownSidecar)
        let symlinkTarget = fixture.root.appendingPathComponent("outside-sidecar.txt")
        try Data("keep".utf8).write(to: symlinkTarget)
        let symlinkSidecar = subagentsDirectory.appendingPathComponent("agent-\(UUID().uuidString).jsonl")
        try FileManager.default.createSymbolicLink(at: symlinkSidecar, withDestinationURL: symlinkTarget)
        await assertProviderRejects { try await provider.deleteSession(fixture.session(sessionID: sessionID)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: symlinkTarget.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: sessionID).path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)
    }

    func testDeleteRecordsUnknownSidecarAndTrashStages() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let sessionID = "diagnostic-session"
        let projectDirectory = try fixture.createProjectDirectory()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let sidecarDirectory = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.createDirectory(at: sidecarDirectory, withIntermediateDirectories: true)
        let unknownEntry = sidecarDirectory.appendingPathComponent("diagnostic-extra.txt")
        try Data("fixture only".utf8).write(to: unknownEntry)
        let recorder = ClaudeDeletionEventRecorder()
        let trashDirectory = fixture.trashDirectory
        let provider = ClaudeCodeSessionProvider(
            configDirectory: fixture.root,
            archiveMetadataURL: fixture.archiveMetadataURL,
            trashItem: { source in
                try FileManager.default.moveItem(
                    at: source,
                    to: trashDirectory.appendingPathComponent(source.lastPathComponent))
            },
            diagnosticRecorder: { event, fields in recorder.record(event, fields: fields) })

        do {
            try await provider.deleteSession(fixture.session(sessionID: sessionID))
            XCTFail("Unknown sidecar contents require separate confirmation")
        } catch {
            XCTAssertEqual(error as? ClaudeCodeSessionProvider.DeletionError, .unknownSidecarContents)
        }

        var events = recorder.snapshot()
        XCTAssertTrue(events.contains { $0.0 == "delete.start" })
        XCTAssertTrue(events.contains { $0.0 == "delete.preflight.failure" })
        XCTAssertTrue(events.contains { $0.0 == "delete.end" && $0.1["outcome"] == "failure" })
        XCTAssertTrue(
            events.contains {
                $0.0 == "delete.sidecar.item"
                    && $0.1["entry_path"]?.hasSuffix("/diagnostic-extra.txt") == true
                    && $0.1["item_kind"] == "regular_file"
                    && $0.1["reason"] == "unexpected_root_content"
            }, "Unexpected sidecar diagnostic events: \(events)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownEntry.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: trashDirectory.path).isEmpty)

        try FileManager.default.removeItem(at: unknownEntry)
        try await provider.forceDeleteSession(fixture.session(sessionID: sessionID))
        events = recorder.snapshot()
        XCTAssertTrue(events.contains { $0.0 == "delete.trash.start" && $0.1["mode"] == "force" })
        XCTAssertTrue(events.contains { $0.0 == "delete.trash.success" && $0.1["mode"] == "force" })
        XCTAssertTrue(events.contains { $0.0 == "delete.end" && $0.1["outcome"] == "success" })
    }

    func testForceDeleteTrashesUnknownNestedSidecarsAndOnlyTheSelectedSession() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = try fixture.createProjectDirectory()
        let sessionID = UUID().uuidString.lowercased()
        let otherID = UUID().uuidString.lowercased()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        try fixture.writeTranscript(sessionID: otherID, in: projectDirectory, lines: transcriptLines())
        let sidecarDirectory = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
        let toolResults = sidecarDirectory.appendingPathComponent("tool-results/nested", isDirectory: true)
        let subagents = sidecarDirectory.appendingPathComponent("subagents", isDirectory: true)
        try FileManager.default.createDirectory(at: toolResults, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try Data("unknown tool result".utf8).write(to: toolResults.appendingPathComponent("image.png"))
        try Data("unknown agent metadata".utf8).write(to: subagents.appendingPathComponent("agent-meta.json"))
        try Data("memory".utf8).write(to: sidecarDirectory.appendingPathComponent("MEMORY.md"))
        let provider = fixture.provider()
        let selected = fixture.session(sessionID: sessionID)
        try await provider.archiveSession(selected)

        do {
            try await provider.deleteSession(selected)
            XCTFail("Unknown sidecars require a separate confirmation")
        } catch {
            XCTAssertEqual(error as? ClaudeCodeSessionProvider.DeletionError, .unknownSidecarContents)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)

        try await provider.forceDeleteSession(selected)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: sessionID).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecarDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: otherID).path))
        let trashedSidecar = fixture.trashDirectory.appendingPathComponent(sessionID, isDirectory: true)
        XCTAssertEqual(
            try Data(contentsOf: trashedSidecar.appendingPathComponent("tool-results/nested/image.png")),
            Data("unknown tool result".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashedSidecar.appendingPathComponent("MEMORY.md").path))
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let restored = try await provider.loadSessions()
        XCTAssertEqual(restored.sessions.first { $0.id == sessionID }?.isArchived, false)
    }

    func testForceDeleteRejectsMismatchedIdentityAndEscapingSessionID() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = try fixture.createProjectDirectory()
        let sessionID = UUID().uuidString.lowercased()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let provider = fixture.provider()

        await assertProviderRejects {
            try await provider.forceDeleteSession(fixture.session(sessionID: sessionID, projectPath: "/tmp/wrong"))
        }
        await assertProviderRejects {
            try await provider.forceDeleteSession(fixture.session(sessionID: "../\(sessionID)"))
        }
        let foreign = SessionRecord(
            id: sessionID, projectPath: "/tmp/claude-project", title: "", createdAt: .distantPast,
            updatedAt: .distantPast, agentID: .codex)
        await assertProviderRejects { try await provider.forceDeleteSession(foreign) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: sessionID).path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)
    }

    func testForceDeleteRejectsRootAndNestedSymlinksWithoutMovingAssets() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = try fixture.createProjectDirectory()
        let sessionID = UUID().uuidString.lowercased()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let sidecar = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
        let protected = fixture.root.appendingPathComponent("protected", isDirectory: true)
        try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
        let protectedFile = protected.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: protectedFile)
        try FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: protected)
        let provider = fixture.provider()
        await assertProviderRejects { try await provider.forceDeleteSession(fixture.session(sessionID: sessionID)) }

        try FileManager.default.removeItem(at: sidecar)
        let nested = sidecar.appendingPathComponent("tool-results/nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: nested.appendingPathComponent("escape.txt"), withDestinationURL: protectedFile)
        await assertProviderRejects { try await provider.forceDeleteSession(fixture.session(sessionID: sessionID)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: sessionID).path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)
    }

    func testForceDeleteRejectsSymlinkedProjectsRoot() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = try fixture.createProjectDirectory()
        let sessionID = UUID().uuidString.lowercased()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let relocated = fixture.root.appendingPathComponent("relocated-projects", isDirectory: true)
        try FileManager.default.moveItem(at: fixture.projects, to: relocated)
        try FileManager.default.createSymbolicLink(at: fixture.projects, withDestinationURL: relocated)

        await assertProviderRejects {
            try await fixture.provider().forceDeleteSession(fixture.session(sessionID: sessionID))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.trashDirectory.path).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: sessionID).path))
    }

    func testForceDeleteReportsPartialTrashFailureExplicitly() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.remove() }
        let projectDirectory = try fixture.createProjectDirectory()
        let sessionID = UUID().uuidString.lowercased()
        try fixture.writeTranscript(sessionID: sessionID, in: projectDirectory, lines: transcriptLines())
        let sidecar = projectDirectory.appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: true)
        try Data("unknown".utf8).write(to: sidecar.appendingPathComponent("notes.txt"))
        let trash = fixture.trashDirectory
        let provider = ClaudeCodeSessionProvider(
            configDirectory: fixture.root, archiveMetadataURL: fixture.archiveMetadataURL,
            trashItem: { source in
                if source.pathExtension == "jsonl" { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.moveItem(at: source, to: trash.appendingPathComponent(source.lastPathComponent))
            })

        do {
            try await provider.forceDeleteSession(fixture.session(sessionID: sessionID))
            XCTFail("A partial move must be reported")
        } catch {
            XCTAssertFalse(error is AgentSessionFailure)
            XCTAssertTrue(error.localizedDescription.contains("此前已确认移入 1 项"))
            XCTAssertTrue(error.localizedDescription.contains("主会话文件移入废纸篓失败"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.transcriptURL(sessionID: sessionID).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent(sessionID).path))
    }

    private func assertProviderRejects(
        file: StaticString = #filePath, line: UInt = #line,
        operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            XCTFail("Expected the provider to reject this unsafe operation", file: file, line: line)
        } catch is AgentSessionFailure {
            // Expected validation failure.
        } catch is ClaudeCodeSessionProvider.DeletionError {
            // Known unchanged failure that requires an explicit second confirmation.
        } catch {
            XCTFail("Expected AgentSessionFailure, got \(error)", file: file, line: line)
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

private final class ClaudeDeletionEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [(String, [String: String])] = []

    func record(_ event: String, fields: [String: String]) {
        lock.lock()
        events.append((event, fields))
        lock.unlock()
    }

    func snapshot() -> [(String, [String: String])] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

private struct ClaudeFixture {
    let root: URL
    let projects: URL
    let archiveMetadataURL: URL
    let trashDirectory: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClaudeCodeSessionProviderTests-\(UUID().uuidString)", isDirectory: true)
        projects = root.appendingPathComponent("projects", isDirectory: true)
        archiveMetadataURL = root.appendingPathComponent("archive", isDirectory: true)
            .appendingPathComponent("ClaudeCodeArchive.json")
        trashDirectory = root.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashDirectory, withIntermediateDirectories: true)
    }

    func createProjectDirectory() throws -> URL {
        let directory = projects.appendingPathComponent("-tmp-claude-project", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func provider() -> ClaudeCodeSessionProvider {
        let destinationDirectory = trashDirectory
        return ClaudeCodeSessionProvider(
            configDirectory: root,
            archiveMetadataURL: archiveMetadataURL,
            trashItem: { source in
                let destination = destinationDirectory.appendingPathComponent(source.lastPathComponent)
                try FileManager.default.moveItem(at: source, to: destination)
            })
    }

    func session(sessionID: String, projectPath: String = "/tmp/claude-project") -> SessionRecord {
        SessionRecord(
            id: sessionID, projectPath: projectPath, title: "", createdAt: .distantPast,
            updatedAt: .distantPast, agentID: .claudeCode)
    }

    func transcriptURL(sessionID: String) -> URL {
        projects.appendingPathComponent("-tmp-claude-project", isDirectory: true)
            .appendingPathComponent(sessionID).appendingPathExtension("jsonl")
    }

    func writeTranscript(sessionID: String, in directory: URL, lines: [String]) throws {
        let url = directory.appendingPathComponent(sessionID).appendingPathExtension("jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}
