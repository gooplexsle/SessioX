import Foundation
import XCTest

@testable import CodexSessionsCore

final class CodexSessionsCoreTests: XCTestCase {
    func testProtocolFramesAcrossUTF8AndNewlineBoundaries() throws {
        let expected: [JSONValue] = [
            .object(["id": .number(1), "result": .object(["title": .string("中文\n会话")])]),
            .object(["method": .string("thread/status/changed"), "params": .object([:])]),
        ]
        var wire = Data([10])
        for value in expected {
            wire.append(try JSONEncoder().encode(value))
            wire.append(10)
        }
        var framer = JSONRPCFramer()
        var received: [JSONValue] = []
        for byte in wire { received += try framer.append(Data([byte])) }
        XCTAssertEqual(received, expected)
    }

    func testProtocolRejectsMalformedFrames() {
        var framer = JSONRPCFramer()
        XCTAssertThrowsError(try framer.append(Data("not-json\n".utf8)))
    }

    func testNotLoadedDoesNotMeanStopped() {
        let status = CodexAPIMapper.status(.object(["type": .string("notLoaded")]))
        XCTAssertEqual(status, .notLoaded)
        XCTAssertEqual(status.label, "未载入当前服务")
        XCTAssertEqual(CodexAPIMapper.status(.object(["type": .string("futureStatus")])), .unknown)
    }

    func testOfficialActiveFlagsAreMapped() {
        XCTAssertEqual(CodexAPIMapper.status(.object(["type": .string("active"), "activeFlags": .array([])])), .active)
        XCTAssertEqual(
            CodexAPIMapper.status(
                .object([
                    "type": .string("active"), "activeFlags": .array([.string("waitingOnApproval")]),
                ])), .waitingOnApproval)
        XCTAssertEqual(
            CodexAPIMapper.status(
                .object([
                    "type": .string("active"), "activeFlags": .array([.string("waitingOnUserInput")]),
                ])), .waitingOnUserInput)
    }

    func testThreadMappingUsesPublicFieldsAndRejectsMissingCWD() throws {
        var fields = thread("mapped").object
        fields["name"] = .string("  标题  ")
        fields["gitInfo"] = .object(["branch": .string("feature/search")])
        fields["source"] = .object(["subAgent": .object(["thread_spawn": .object([:])])])
        let record = try CodexAPIMapper.thread(.object(fields), archived: true)
        XCTAssertEqual(record.title, "标题")
        XCTAssertEqual(record.branch, "feature/search")
        XCTAssertEqual(record.historyMode, "paginated")
        XCTAssertTrue(record.isSubagent)
        XCTAssertTrue(record.isArchived)
        fields.removeValue(forKey: "cwd")
        XCTAssertThrowsError(try CodexAPIMapper.thread(.object(fields), archived: false))
    }

    func testProjectGroupingDistinguishesFoldersWithSameName() throws {
        let records = try [
            thread("first", cwd: "/tmp/codex-tests/work/project"),
            thread("second", cwd: "/tmp/codex-tests/home/project"),
        ]
        .map { try CodexAPIMapper.thread($0, archived: false) }
        let projects = SessionQuery.projects(sessions: records, favorites: [], showSubagents: false)
        XCTAssertEqual(projects.count, 2)
        XCTAssertEqual(Set(projects.map(\.name)), ["project"])
        XCTAssertEqual(Set(projects.map(\.path)).count, 2)
    }

    func testQueryCombinesTermsAndHonorsArchiveAndSubagentScopes() throws {
        var main = try CodexAPIMapper.thread(thread("main"), archived: false)
        main.title = "修复搜索分页"
        main.branch = "fix/pagination"
        let archived = SessionRecord(
            id: "archived", projectPath: main.projectPath, title: main.title,
            createdAt: main.createdAt, updatedAt: main.updatedAt, isArchived: true)
        let child = SessionRecord(
            id: "child", projectPath: main.projectPath, title: "子代理",
            createdAt: main.createdAt, updatedAt: main.updatedAt, isSubagent: true)
        let records = [main, archived, child]
        let matching = SessionQuery.filter(
            records, project: main.projectPath, scope: .all, search: "搜索 pagination",
            favorites: [], showSubagents: false)
        XCTAssertEqual(matching.map(\.id), ["main"])
        XCTAssertEqual(
            SessionQuery.filter(
                records, project: nil, scope: .archived, search: "", favorites: [], showSubagents: false
            ).map(\.id), ["archived"])
        XCTAssertEqual(
            SessionQuery.filter(records, project: nil, scope: .all, search: "", favorites: [], showSubagents: true)
                .count, 2)
        for scope in SessionScope.allCases {
            XCTAssertEqual(
                SessionQuery.count(
                    records, project: main.projectPath, scope: scope, search: "", favorites: [], showSubagents: false),
                SessionQuery.filter(
                    records, project: main.projectPath, scope: scope, search: "", favorites: [], showSubagents: false
                ).count,
                "count should match filtered result for \(scope)"
            )
        }
    }

    func testPreferencesMigrateWithGhosttyDefault() throws {
        let preferences = try JSONDecoder().decode(AppPreferences.self, from: Data("{\"appearance\":\"dark\"}".utf8))
        XCTAssertEqual(preferences.terminal, .ghostty)
        XCTAssertEqual(preferences.appearance, "dark")
        let roundTrip = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(roundTrip.terminal, .ghostty)
    }

    func testLegacyManuallyAddedProjectsDoNotBecomeHistoryProjects() throws {
        let legacy: JSONValue = .object([
            "addedProjects": .array([.string("/tmp/codex-tests/manual-only")]),
            "favoriteProjects": .array([.string("/tmp/codex-tests/manual-only")]),
            "favoriteSessions": .array([.string("history")]),
            "appearance": .string("dark"), "terminal": .string("terminal"),
        ])
        let preferences = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(legacy))
        let session = try CodexAPIMapper.thread(thread("history", cwd: "/tmp/codex-tests/history"), archived: false)
        let projects = SessionQuery.projects(
            sessions: [session], favorites: preferences.favoriteProjects, showSubagents: false)
        XCTAssertEqual(projects.map(\.path), [session.projectPath])
        XCTAssertEqual(preferences.favoriteSessions, ["history"])
        XCTAssertEqual(preferences.appearance, "dark")
        XCTAssertEqual(preferences.terminal, .terminal)
        XCTAssertTrue(
            SessionQuery.projects(sessions: [], favorites: preferences.favoriteProjects, showSubagents: false).isEmpty)
        let retainedProject = SessionQuery.projects(
            sessions: [], favorites: [], showSubagents: false,
            knownProjects: ["/tmp/codex-tests/retained"])
        XCTAssertEqual(retainedProject.map(\.path), ["/tmp/codex-tests/retained"])
        XCTAssertEqual(retainedProject.first?.sessionCount, 0)
        XCTAssertNil(retainedProject.first?.lastActivity)
        let encoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(preferences))
        XCTAssertNil(encoded.object["addedProjects"])
    }

    func testProjectGroupingDeduplicatesHistoryPathsAndHonorsSubagentVisibility() throws {
        var archived = try CodexAPIMapper.thread(thread("archived", cwd: "/tmp/codex-tests/project"), archived: true)
        archived.updatedAt = Date(timeIntervalSince1970: 3000)
        let active = try CodexAPIMapper.thread(thread("active", cwd: "/tmp/codex-tests/project/./"), archived: false)
        var child = try CodexAPIMapper.thread(thread("child", cwd: "/tmp/codex-tests/child-only"), archived: false)
        child.isSubagent = true
        let archivedOnly = try CodexAPIMapper.thread(
            thread("archived-only", cwd: "/tmp/codex-tests/old-project"), archived: true)
        let sessions = [active, archived, child, archivedOnly]
        let projects = SessionQuery.projects(sessions: sessions, favorites: [active.projectPath], showSubagents: false)
        XCTAssertEqual(Set(projects.map(\.path)), [active.projectPath, archivedOnly.projectPath])
        XCTAssertEqual(projects.first?.path, active.projectPath)
        XCTAssertEqual(projects.first?.sessionCount, 1)
        XCTAssertEqual(projects.first?.lastActivity, archived.updatedAt)
        XCTAssertEqual(projects.first(where: { $0.path == archivedOnly.projectPath })?.sessionCount, 0)
        let withSubagents = SessionQuery.projects(sessions: sessions, favorites: [], showSubagents: true)
        XCTAssertEqual(
            Set(withSubagents.map(\.path)), [active.projectPath, archivedOnly.projectPath, child.projectPath])
    }

    func testShellQuotingPreservesSpecialCharactersWithoutExpansion() throws {
        let values = [
            "项目 with spaces", "single'quote", "$(printf EXPANDED)", "`printf EXPANDED`", "semi;colon", "line\nbreak",
        ]
        let child = Process()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/zsh")
        child.arguments = ["-f", "-c", "printf '%s\\0' " + values.map(TerminalCommand.quote).joined(separator: " ")]
        child.standardOutput = output
        try child.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        XCTAssertEqual(data, Data((values.joined(separator: "\0") + "\0").utf8))
    }

    func testGhosttyConfigurationPreservesDirectoryEnvironmentAndResumeArguments() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "GhosttyCommand-" + UUID().uuidString)
        let project = directory.appendingPathComponent("中文 project's $(printf literal)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("Codex CLI's executable")
        try "#!/bin/sh\nprintf '%s\\0' \"$PWD\" \"$CODEX_HOME\" \"$@\"\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let projectPath = project.resolvingSymlinksInPath().path
        let home = "/tmp/Codex Home's $(printf literal)\nsecond line"
        let configuration = TerminalCommand.ghosttyConfiguration(
            executable: executable.path, projectPath: projectPath,
            codexHome: home, sessionID: "session-id", inheritedPath: "/custom/bin")
        let record = configuration.descriptor
        XCTAssertEqual(record.forKeyword("GScD")?.stringValue, projectPath)
        XCTAssertEqual(record.forKeyword("GScC")?.stringValue, configuration.command)
        XCTAssertEqual(record.forKeyword("GScE")?.atIndex(1)?.stringValue, "CODEX_HOME=" + home)
        XCTAssertFalse(try XCTUnwrap(configuration.command).hasPrefix("exec "))
        XCTAssertTrue(try XCTUnwrap(configuration.command).contains("'resume' 'session-id' '--cd'"))
        let child = Process()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", try XCTUnwrap(configuration.command)]
        child.currentDirectoryURL = project
        child.environment = ProcessInfo.processInfo.environment
        for assignment in configuration.environment {
            let parts = assignment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            child.environment?[String(parts[0])] = String(parts[1])
        }
        child.standardOutput = output
        try child.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        let received = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(received.count, 6)
        XCTAssertEqual(URL(fileURLWithPath: try XCTUnwrap(received.first)).resolvingSymlinksInPath().path, projectPath)
        XCTAssertEqual(Array(received.dropFirst()), [home, "resume", "session-id", "--cd", projectPath])
        let shell = TerminalCommand.ghosttyConfiguration(executable: nil, projectPath: projectPath, codexHome: home)
        XCTAssertNil(shell.command)
        XCTAssertTrue(shell.environment.isEmpty)
        XCTAssertNil(shell.descriptor.forKeyword("GScC"))
    }

    func testGhosttyOpensTabInExistingFrontWindow() throws {
        let window = NSAppleEventDescriptor(string: "existing-window-reference")
        var events: [NSAppleEventDescriptor] = []
        let automation = GhosttyAutomation(target: .null()) { event in
            events.append(event)
            return self.appleEventReply(
                result: events.count == 1 ? window : NSAppleEventDescriptor(string: "created-tab"))
        }
        XCTAssertEqual(try automation.open(GhosttySurfaceConfiguration(projectPath: "/tmp/project")), .tab)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].eventID, kAEGetData)
        XCTAssertEqual(events[1].eventID, GhosttyAutomation.code("NTab"))
        XCTAssertEqual(
            events[1].paramDescriptor(forKeyword: GhosttyAutomation.code("GNtW"))?.stringValue, window.stringValue)
        XCTAssertEqual(
            events[1].paramDescriptor(forKeyword: GhosttyAutomation.code("GNtS"))?.forKeyword("GScD")?.stringValue,
            "/tmp/project")
    }

    func testGhosttyCreatesWindowOnlyWhenNoFrontWindowExists() throws {
        let missingDescriptors = [
            NSAppleEventDescriptor.null(), NSAppleEventDescriptor(typeCode: GhosttyAutomation.code("msng")),
            try XCTUnwrap(NSAppleEventDescriptor(descriptorType: GhosttyAutomation.code("msng"), data: Data())),
        ]
        for missing in missingDescriptors {
            var events: [NSAppleEventDescriptor] = []
            let automation = GhosttyAutomation(target: .null()) { event in
                events.append(event)
                return self.appleEventReply(
                    result: events.count == 1 ? missing : NSAppleEventDescriptor(string: "created-window"))
            }
            XCTAssertEqual(try automation.open(GhosttySurfaceConfiguration(projectPath: "/tmp/project")), .window)
            XCTAssertEqual(events.count, 2)
            XCTAssertEqual(events[1].eventID, GhosttyAutomation.code("NWin"))
            XCTAssertNil(events[1].paramDescriptor(forKeyword: GhosttyAutomation.code("GNtW")))
        }
    }

    func testGhosttyPermissionDenialDoesNotOpenWindow() {
        var calls = 0
        let automation = GhosttyAutomation(target: .null()) { _ in
            calls += 1
            return self.appleEventReply(error: -1743)
        }
        XCTAssertThrowsError(try automation.open(GhosttySurfaceConfiguration(projectPath: "/tmp/project"))) { error in
            XCTAssertTrue(error.localizedDescription.contains("自动化"))
        }
        XCTAssertEqual(calls, 1)
    }

    func testGhosttyTabFailureDoesNotFallBackToNewWindow() {
        var events: [NSAppleEventDescriptor] = []
        let automation = GhosttyAutomation(target: .null()) { event in
            events.append(event)
            return events.count == 1
                ? self.appleEventReply(result: NSAppleEventDescriptor(string: "existing-window"))
                : self.appleEventReply(error: -1712)
        }
        XCTAssertThrowsError(try automation.open(GhosttySurfaceConfiguration(projectPath: "/tmp/project")))
        XCTAssertEqual(events.count, 2)
        XCTAssertFalse(events.contains { $0.eventID == GhosttyAutomation.code("NWin") })
    }

    func testDeleteUsesOfficialThreadAPIWithOnlySelectedIdentifier() async throws {
        let client = ScriptedClient([("thread/delete", .object([:]))])
        try await SessionRepository(client: client).deleteSession(id: "selected-session")
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
        XCTAssertEqual(calls[0].params, .object(["threadId": .string("selected-session")]))
        let remaining = await client.remainingResponses()
        XCTAssertEqual(remaining, 0)
    }

    func testDeletePropagatesOfficialErrorWithoutFallbackOrRetry() async throws {
        for code in [-32601, -32600] {
            let expected = AppServerFailure(code: code, message: "Deletion is unavailable for this thread")
            let client = ScriptedClient(failure: expected)
            do {
                try await SessionRepository(client: client).deleteSession(id: "selected-session")
                XCTFail("Official deletion failures must reach the caller")
            } catch let error as AppServerFailure {
                XCTAssertEqual(error.code, expected.code)
                XCTAssertEqual(error.message, expected.message)
            }
            let calls = await client.recordedCalls()
            XCTAssertEqual(calls.map(\.method), ["thread/delete"])
        }
    }

    func testDeleteRejectsEmptyIdentifierWithoutSendingRequest() async throws {
        let client = ScriptedClient([])
        do {
            try await SessionRepository(client: client).deleteSession(id: "")
            XCTFail("Deleting requires an explicit session identifier")
        } catch let error as AppServerFailure {
            XCTAssertTrue(error.message.contains("会话 ID"))
        }
        let calls = await client.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
    }

    func testDeleteDoesNotReportSuccessForMalformedResponse() async throws {
        let client = ScriptedClient([("thread/delete", .null)])
        do {
            try await SessionRepository(client: client).deleteSession(id: "selected-session")
            XCTFail("A malformed response must not confirm deletion")
        } catch let error as AppServerFailure {
            XCTAssertTrue(error.message.contains("无法确认删除结果"))
        }
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.map(\.method), ["thread/delete"])
    }

    func testListUsesOfficialPaginationForActiveAndArchivedHistory() async throws {
        let client = ScriptedClient([
            ("thread/list", page([thread("first")], cursor: "next-page")),
            ("thread/list", page([thread("second")])),
            ("thread/list", page([thread("archived")])),
        ])
        let snapshot = try await SessionRepository(client: client).loadSessions(showSubagents: true)
        XCTAssertEqual(Set(snapshot.sessions.map(\.id)), ["first", "second", "archived"])
        XCTAssertEqual(snapshot.sessions.first(where: { $0.id == "archived" })?.isArchived, true)
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.map(\.method), ["thread/list", "thread/list", "thread/list"])
        XCTAssertEqual(calls[1].params["cursor"], .string("next-page"))
        XCTAssertEqual(calls[0].params["archived"], .bool(false))
        XCTAssertEqual(calls[2].params["archived"], .bool(true))
        XCTAssertEqual(calls[0].params["modelProviders"], .array([]))
        XCTAssertTrue(calls[0].params["sourceKinds"].array.contains(.string("subAgentReview")))
        let remaining = await client.remainingResponses()
        XCTAssertEqual(remaining, 0)
    }

    func testListRejectsRepeatingCursors() async throws {
        let client = ScriptedClient([
            ("thread/list", page([], cursor: "repeated")), ("thread/list", page([], cursor: "repeated")),
        ])
        do {
            _ = try await SessionRepository(client: client).loadSessions()
            XCTFail("A repeated cursor must stop pagination")
        } catch let error as AppServerFailure {
            XCTAssertTrue(error.message.contains("重复"))
        }
    }

    func testTranscriptPageMakesOneRequestAndKeepsChronologyWithoutDuplicates() async throws {
        let client = ScriptedClient([
            (
                "thread/items/list",
                page(
                    [
                        entry(message("third", text: "最新回答")),
                        entry(
                            .object([
                                "id": .string("reasoning"), "type": .string("reasoning"), "text": .string("hidden"),
                            ])),
                        entry(message("second", text: "问题", role: "userMessage")),
                        entry(message("second", text: "重复问题", role: "userMessage")),
                        entry(message("first", text: "早期回答")),
                    ], cursor: "older")
            )
        ])
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let result = try await SessionRepository(client: client).loadTranscriptPage(for: session)
        XCTAssertEqual(result.messages.map(\.id), ["first", "second", "third"])
        XCTAssertEqual(result.messages[1].text, "问题")
        XCTAssertEqual(result.nextCursor, "older")
        XCTAssertTrue(result.warnings.isEmpty)
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].method, "thread/items/list")
        XCTAssertEqual(calls[0].params["threadId"], .string(session.id))
        XCTAssertEqual(calls[0].params["limit"], .number(100))
        XCTAssertEqual(calls[0].params["sortDirection"], .string("desc"))
        XCTAssertNil(calls[0].params.object["cursor"])
    }

    func testTranscriptPagePreservesEveryVisibleMessageAndOpaqueCursor() async throws {
        let entries = (0..<100).reversed().map { entry(message("message-\($0)", text: "测试消息 \($0)")) }
        let cursor = "opaque +/= 游标"
        let client = ScriptedClient([("thread/items/list", page(entries, cursor: "older-page"))])
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let result = try await SessionRepository(client: client).loadTranscriptPage(for: session, cursor: cursor)
        XCTAssertEqual(result.messages.map(\.id), (0..<100).map { "message-\($0)" })
        XCTAssertEqual(result.nextCursor, "older-page")
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].params["cursor"], .string(cursor))
    }

    func testTranscriptPageReturnsEmptyVisiblePageWithoutFollowingCursor() async throws {
        let client = ScriptedClient([
            (
                "thread/items/list",
                page(
                    [
                        entry(
                            .object([
                                "id": .string("reasoning"), "type": .string("reasoning"), "text": .string("hidden"),
                            ])),
                        entry(
                            .object([
                                "id": .string("tool"), "type": .string("commandExecution"), "command": .string("pwd"),
                            ])),
                    ], cursor: "older")
            )
        ])
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let result = try await SessionRepository(client: client).loadTranscriptPage(for: session)
        XCTAssertTrue(result.messages.isEmpty)
        XCTAssertEqual(result.nextCursor, "older")
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 1)
    }

    func testTranscriptPageIncludesToolsOnlyWhenRequested() async throws {
        let client = ScriptedClient([
            (
                "thread/items/list",
                page([
                    entry(
                        .object(["id": .string("reasoning"), "type": .string("reasoning"), "text": .string("hidden")])),
                    entry(
                        .object(["id": .string("tool"), "type": .string("commandExecution"), "command": .string("pwd")])
                    ),
                ])
            )
        ])
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let result = try await SessionRepository(client: client).loadTranscriptPage(for: session, includeTools: true)
        XCTAssertEqual(result.messages.map(\.id), ["tool"])
        XCTAssertEqual(result.messages.first?.role, .tool)
        XCTAssertNil(result.nextCursor)
    }

    func testTranscriptPageRejectsInvalidResponseAndCursorFormats() async throws {
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let invalidResponses: [JSONValue] = [
            .object([:]),
            .object(["data": .string("invalid"), "nextCursor": .null]),
            .object(["data": .array([]), "nextCursor": .number(100)]),
            .object(["data": .array([]), "nextCursor": .object([:])]),
        ]
        for response in invalidResponses {
            let client = ScriptedClient([("thread/items/list", response)])
            do {
                _ = try await SessionRepository(client: client).loadTranscriptPage(for: session)
                XCTFail("Invalid page formats must fail explicitly")
            } catch let error as AppServerFailure {
                XCTAssertTrue(error.message.contains("格式不受支持"))
            }
            let calls = await client.recordedCalls()
            XCTAssertEqual(calls.count, 1)
        }
    }

    func testTranscriptPageRejectsUnchangedCursor() async throws {
        let client = ScriptedClient([("thread/items/list", page([], cursor: "repeated"))])
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        do {
            _ = try await SessionRepository(client: client).loadTranscriptPage(for: session, cursor: "repeated")
            XCTFail("A page must advance its cursor")
        } catch let error as AppServerFailure {
            XCTAssertTrue(error.message.contains("重复"))
        }
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 1)
    }

    func testTranscriptPageRejectsLegacyAndUnknownHistoryWithoutRequests() async throws {
        for mode in ["legacy", "future"] {
            let client = ScriptedClient([])
            let session = try CodexAPIMapper.thread(thread("conversation", historyMode: mode), archived: false)
            do {
                _ = try await SessionRepository(client: client).loadTranscriptPage(for: session)
                XCTFail("Only paginated history supports page requests")
            } catch let error as AppServerFailure {
                XCTAssertTrue(error.message.contains("不支持单页读取"))
            }
            let calls = await client.recordedCalls()
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testPaginatedTranscriptSkipsReasoningDeduplicatesAndKeepsChronology() async throws {
        let client = ScriptedClient([
            (
                "thread/items/list",
                page(
                    [
                        entry(message("third", text: "最新回答")),
                        entry(
                            .object([
                                "id": .string("reasoning"), "type": .string("reasoning"), "text": .string("hidden"),
                            ])),
                        entry(message("second", text: "问题", role: "userMessage")),
                    ], cursor: "older")
            ),
            (
                "thread/items/list",
                page([
                    entry(message("second", text: "问题", role: "userMessage")), entry(message("first", text: "早期回答")),
                ])
            ),
        ])
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let result = try await SessionRepository(client: client).loadTranscript(for: session, limit: 3)
        XCTAssertEqual(result.messages.map(\.id), ["first", "second", "third"])
        XCTAssertFalse(result.hasEarlierMessages)
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.map(\.method), ["thread/items/list", "thread/items/list"])
        XCTAssertEqual(calls[0].params["sortDirection"], .string("desc"))
        XCTAssertEqual(calls[1].params["cursor"], .string("older"))
    }

    func testPaginatedTranscriptStopsAtExactLimitWithoutAnExtraRequest() async throws {
        let client = ScriptedClient([
            (
                "thread/items/list",
                page(
                    [
                        entry(message("second", text: "最新回答")),
                        entry(message("first", text: "问题", role: "userMessage")),
                    ], cursor: "older")
            ),
            ("thread/items/list", page([entry(message("oldest", text: "不应额外读取"))])),
        ])
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let result = try await SessionRepository(client: client).loadTranscript(for: session, limit: 2)
        XCTAssertEqual(result.messages.map(\.id), ["first", "second"])
        XCTAssertTrue(result.hasEarlierMessages)
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.count, 1)
        let remaining = await client.remainingResponses()
        XCTAssertEqual(remaining, 1)
    }

    func testPaginatedTranscriptRejectsInvalidCursorBeforeReturningPartialHistory() async throws {
        let session = try CodexAPIMapper.thread(thread("conversation"), archived: false)
        let cursor = "opaque +/= 游标"
        for invalidCursor: JSONValue in [.number(100), .object([:])] {
            let client = ScriptedClient([
                ("thread/items/list", page([entry(message("latest", text: "最新回答"))], cursor: cursor)),
                (
                    "thread/items/list",
                    .object([
                        "data": .array([entry(message("oldest", text: "早期回答"))]),
                        "nextCursor": invalidCursor,
                    ])
                ),
            ])
            do {
                _ = try await SessionRepository(client: client).loadTranscript(for: session)
                XCTFail("An invalid cursor must not return partial history as complete")
            } catch let error as AppServerFailure {
                XCTAssertEqual(error.message, "Codex thread/items/list 分页游标格式不受支持。")
            }
            let calls = await client.recordedCalls()
            XCTAssertEqual(calls.map(\.method), ["thread/items/list", "thread/items/list"])
            XCTAssertEqual(calls[1].params["cursor"], .string(cursor))
            let remaining = await client.remainingResponses()
            XCTAssertEqual(remaining, 0)
        }
    }

    func testLegacyTranscriptUsesReadAPI() async throws {
        let result: JSONValue = .object([
            "thread": .object([
                "turns": .array([
                    .object([
                        "startedAt": .number(1000),
                        "items": .array([
                            message("user", text: "问题", role: "userMessage"), message("assistant", text: "回答"),
                        ]),
                    ])
                ])
            ])
        ])
        let client = ScriptedClient([("thread/read", result)])
        let session = try CodexAPIMapper.thread(thread("legacy", historyMode: "legacy"), archived: false)
        let transcript = try await SessionRepository(client: client).loadTranscript(for: session, limit: 1)
        XCTAssertEqual(transcript.messages.map(\.id), ["assistant"])
        XCTAssertTrue(transcript.hasEarlierMessages)
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls[0].params["includeTurns"], .bool(true))
    }

    func testUnknownHistoryModeFailsWithoutPrivateStorageFallback() async throws {
        let client = ScriptedClient([])
        let session = try CodexAPIMapper.thread(thread("future", historyMode: "future"), archived: false)
        do {
            _ = try await SessionRepository(client: client).loadTranscript(for: session)
            XCTFail("Unsupported history must be explicit")
        } catch let error as AppServerFailure {
            XCTAssertTrue(error.message.contains("尚未受支持"))
        }
        let calls = await client.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
    }

    private func thread(
        _ identifier: String, cwd: String = "/tmp/codex-tests/project", historyMode: String = "paginated"
    ) -> JSONValue {
        .object([
            "id": .string(identifier), "cwd": .string(cwd), "createdAt": .number(1000), "updatedAt": .number(2000),
            "preview": .string("首条消息"), "source": .string("cli"), "historyMode": .string(historyMode),
            "status": .object(["type": .string("notLoaded")]),
        ])
    }

    private func page(_ values: [JSONValue], cursor: String? = nil) -> JSONValue {
        .object(["data": .array(values), "nextCursor": cursor.map(JSONValue.string) ?? .null])
    }

    private func message(_ identifier: String, text: String, role: String = "agentMessage") -> JSONValue {
        if role == "userMessage" {
            return .object([
                "id": .string(identifier), "type": .string(role),
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            ])
        }
        return .object(["id": .string(identifier), "type": .string(role), "text": .string(text)])
    }

    private func entry(_ item: JSONValue) -> JSONValue {
        .object(["item": item, "turnId": .string("turn"), "startedAtMs": .number(2_000_000)])
    }

    private func appleEventReply(result: NSAppleEventDescriptor = .null(), error: Int32 = 0) -> NSAppleEventDescriptor {
        let reply = NSAppleEventDescriptor(
            eventClass: kCoreEventClass, eventID: kAEAnswer, targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        reply.setParam(result, forKeyword: keyDirectObject)
        if error != 0 { reply.setParam(NSAppleEventDescriptor(int32: error), forKeyword: keyErrorNumber) }
        return reply
    }
}

private extension NSAppleEventDescriptor {
    func forKeyword(_ keyword: String) -> NSAppleEventDescriptor? {
        self.forKeyword(GhosttyAutomation.code(keyword))
    }
}

private actor ScriptedClient: AppServerRequesting {
    struct Call: Sendable {
        let method: String
        let params: JSONValue
    }
    private var responses: [(String, JSONValue)]
    private var calls: [Call] = []
    private var failure: AppServerFailure?

    init(_ responses: [(String, JSONValue)]) { self.responses = responses }

    init(failure: AppServerFailure) {
        self.responses = []
        self.failure = failure
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        calls.append(Call(method: method, params: params))
        if let failure { throw failure }
        guard !responses.isEmpty else { throw AppServerFailure(message: "Unexpected API call: \(method)") }
        let response = responses.removeFirst()
        guard response.0 == method else { throw AppServerFailure(message: "Unexpected API method: \(method)") }
        return response.1
    }

    func recordedCalls() -> [Call] { calls }
    func remainingResponses() -> Int { responses.count }
}
