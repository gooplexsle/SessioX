import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class StartupDiagnosticTests: XCTestCase {
    @MainActor
    func testRefreshRecordsAnonymousProjectStatisticsWithoutExtraRequests() async throws {
        let fixture = try StartupDiagnosticFixture()
        defer { fixture.remove() }
        let privatePath = fixture.directory.appendingPathComponent("PrivateProjectName").path
        let client = StartupDiagnosticClient(
            active: [thread("private-active-id", path: privatePath)],
            archived: [thread("private-archived-id", path: privatePath)])
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL, demo: false,
            diagnosticLog: fixture.log)
        store.preferences.removedProjects = [ProjectPath.canonical(privatePath)]

        await store.refresh()

        let entries = try await fixture.entries()
        XCTAssertEqual(entries.filter { $0.event == "app.startup" }.count, 1)
        let api = try XCTUnwrap(entries.first { $0.event == "api.thread_list.success" })
        XCTAssertEqual(api.fields["count"], "2")
        XCTAssertEqual(api.fields["active_count"], "1")
        XCTAssertEqual(api.fields["archived_count"], "1")
        let refreshed = try XCTUnwrap(entries.first { $0.event == "session.refresh.success" })
        XCTAssertEqual(refreshed.fields["agent_id"], AgentID.codex.rawValue)
        XCTAssertEqual(refreshed.fields["visible_project_count"], "0")
        XCTAssertEqual(refreshed.fields["hidden_project_count"], "1")
        let summary = try XCTUnwrap(entries.first { $0.event == "session.project_summary" })
        XCTAssertEqual(
            summary.fields["project_token"], fixture.log.projectToken(for: ProjectPath.canonical(privatePath)))
        XCTAssertEqual(summary.fields["name_length"], String("PrivateProjectName".count))
        XCTAssertEqual(summary.fields["hidden"], "true")
        let methods = await client.methods()
        XCTAssertEqual(methods, ["thread/list", "thread/list"])
        let snapshot = try String(contentsOf: fixture.snapshotURL, encoding: .utf8)
        for privateValue in [
            privatePath, "PrivateProjectName", "private-active-id", "private-archived-id", "PrivateTitle",
            "PrivatePreview",
        ] {
            XCTAssertFalse(snapshot.contains(privateValue), privateValue)
        }
        XCTAssertFalse(entries.contains { $0.event == "connection.selected" || $0.event == "appserver.ready" })
        await store.shutdown()
    }

    @MainActor
    func testRefreshFailureRecordsErrorTypeAndRPCCodeWithoutErrorText() async throws {
        let fixture = try StartupDiagnosticFixture()
        defer { fixture.remove() }
        let privateMessage = "PrivateFailure /Users/private-user/private-project private-session-id"
        let client = StartupDiagnosticClient(failure: AppServerFailure(code: -32600, message: privateMessage))
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL, demo: false,
            diagnosticLog: fixture.log)

        await store.refresh()

        let entries = try await fixture.entries()
        let failed = try XCTUnwrap(entries.first { $0.event == "session.refresh.failure" })
        XCTAssertEqual(failed.fields["rpc_code"], "-32600")
        XCTAssertTrue(failed.fields["error_type"]?.hasSuffix("AppServerFailure") == true)
        XCTAssertFalse(try String(contentsOf: fixture.snapshotURL, encoding: .utf8).contains(privateMessage))
        XCTAssertEqual(store.errorMessage, privateMessage)
        let methods = await client.methods()
        XCTAssertEqual(methods, ["thread/list"])
        await store.shutdown()
    }

    @MainActor
    func testProjectSummaryIsLimitedToOneHundredEntries() async throws {
        let fixture = try StartupDiagnosticFixture()
        defer { fixture.remove() }
        let threads = (0..<103).map { index in
            thread(
                "private-id-\(index)", path: fixture.directory.appendingPathComponent("private-project-\(index)").path)
        }
        let client = StartupDiagnosticClient(active: threads)
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL, demo: false,
            diagnosticLog: fixture.log)

        await store.refresh()

        let entries = try await fixture.entries()
        XCTAssertEqual(entries.filter { $0.event == "session.project_summary" }.count, 100)
        let refreshed = try XCTUnwrap(entries.first { $0.event == "session.refresh.success" })
        XCTAssertEqual(refreshed.fields["project_count"], "103")
        XCTAssertEqual(refreshed.fields["project_entries_logged"], "100")
        let methods = await client.methods()
        XCTAssertEqual(methods, ["thread/list", "thread/list"])
        await store.shutdown()
    }

    @MainActor
    func testDefaultStoresAndDemoDoNotEnableDiagnosticLogging() async throws {
        let fixture = try StartupDiagnosticFixture()
        defer { fixture.remove() }
        let regular = AppStore(
            repository: SessionRepository(client: StartupDiagnosticClient()),
            preferencesURL: fixture.preferencesURL, demo: false)
        XCTAssertNil(regular.diagnosticLog)
        XCTAssertFalse(regular.canExportDiagnostics)
        let demo = AppStore(preferencesURL: fixture.preferencesURL, demo: true, diagnosticLog: fixture.log)
        await demo.refresh()
        XCTAssertNil(demo.diagnosticLog)
        XCTAssertFalse(demo.canExportDiagnostics)
        let entries = try await fixture.entries()
        XCTAssertTrue(entries.isEmpty)
        await regular.shutdown()
        await demo.shutdown()
    }

    private func thread(_ identifier: String, path: String) -> JSONValue {
        .object([
            "id": .string(identifier), "cwd": .string(path), "name": .string("PrivateTitle"),
            "preview": .string("PrivatePreview"), "createdAt": .number(100), "updatedAt": .number(200),
        ])
    }
}

private struct StartupDiagnosticEntry: Decodable {
    let event: String
    let fields: [String: String]
}

private struct StartupDiagnosticFixture {
    let directory: URL
    let log: DiagnosticLog
    var preferencesURL: URL { directory.appendingPathComponent("preferences.json") }
    var snapshotURL: URL { directory.appendingPathComponent("snapshot.jsonl") }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "StartupDiagnosticTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        log = DiagnosticLog(directoryURL: directory.appendingPathComponent("logs", isDirectory: true))
    }

    func entries() async throws -> [StartupDiagnosticEntry] {
        try await log.exportSnapshot(to: snapshotURL)
        return try Data(contentsOf: snapshotURL).split(separator: 0x0A).map {
            try JSONDecoder().decode(StartupDiagnosticEntry.self, from: Data($0))
        }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private actor StartupDiagnosticClient: AppServerRequesting {
    let active: [JSONValue]
    let archived: [JSONValue]
    let failure: AppServerFailure?
    private var recordedMethods: [String] = []

    init(active: [JSONValue] = [], archived: [JSONValue] = [], failure: AppServerFailure? = nil) {
        self.active = active
        self.archived = archived
        self.failure = failure
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        recordedMethods.append(method)
        if let failure { throw failure }
        guard method == "thread/list" else { throw AppServerFailure(message: "Unexpected diagnostic test request") }
        return .object(["data": .array(params["archived"].bool == true ? archived : active), "nextCursor": .null])
    }

    func methods() -> [String] { recordedMethods }
}
