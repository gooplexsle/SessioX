import Foundation
import XCTest

@testable import CodexSessions

final class DiagnosticLogTests: XCTestCase {
    func testSnapshotFlushesQueuedRecordsInOrderAsValidJSONLines() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = DiagnosticLog(directoryURL: root.appendingPathComponent("missing/nested/logs"))
        for index in 0..<40 {
            log.record("startup.step", fields: ["sequence": String(index), "encoding": "引号\"和\n换行\\"])
        }
        let output = root.appendingPathComponent("snapshot.jsonl")
        try await log.exportSnapshot(to: output)
        let data = try Data(contentsOf: output)
        let entries = try decodeEntries(data)
        XCTAssertEqual(entries.count, 40)
        XCTAssertEqual(data.last, 0x0A)
        XCTAssertEqual(entries.map { $0.fields["sequence"] }, (0..<40).map { Optional(String($0)) })
        XCTAssertEqual(Set(entries.map(\.runID)).count, 1)
        XCTAssertNotNil(entries.first.flatMap { UUID(uuidString: $0.runID) })
        for entry in entries {
            XCTAssertEqual(entry.event, "startup.step")
            XCTAssertEqual(entry.fields["encoding"], "引号\"和\n换行\\")
            XCTAssertNotNil(ISO8601DateFormatter().date(from: entry.timestamp))
        }
    }

    func testProjectTokensCorrelateWithinRunAndChangeBetweenRunsWithoutSerializingPath() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("logs")
        let syntheticPath = "/Users/synthetic-account/Private Project Name"
        let first = DiagnosticLog(directoryURL: directory)
        let firstToken = first.projectToken(for: syntheticPath)
        XCTAssertEqual(firstToken, first.projectToken(for: syntheticPath))
        XCTAssertNotEqual(firstToken, first.projectToken(for: syntheticPath + "/another"))
        XCTAssertNotNil(firstToken.range(of: "^[0-9a-f]{16}$", options: .regularExpression))
        first.record("project.summary", fields: ["project": firstToken])
        try await first.exportSnapshot(to: root.appendingPathComponent("first.jsonl"))

        let second = DiagnosticLog(directoryURL: directory)
        let secondToken = second.projectToken(for: syntheticPath)
        XCTAssertNotEqual(firstToken, secondToken)
        second.record("project.summary", fields: ["project": secondToken])
        let output = root.appendingPathComponent("second.jsonl")
        try await second.exportSnapshot(to: output)
        let data = try Data(contentsOf: output)
        let serialized = String(decoding: data, as: UTF8.self)
        let entries = try decodeEntries(data)
        XCTAssertEqual(entries.map { $0.fields["project"] }, [firstToken, secondToken])
        XCTAssertEqual(Set(entries.map(\.runID)).count, 2)
        XCTAssertFalse(serialized.contains(syntheticPath))
        XCTAssertFalse(serialized.contains("Private Project Name"))
        XCTAssertFalse(serialized.contains("synthetic-account"))
    }

    func testClaudeProviderDeletionRecorderTokensPathsAndFiltersUnknownFields() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = DiagnosticLog(directoryURL: root.appendingPathComponent("logs"))
        let sessionID = "private-session-id"
        let projectPath = "/Users/private-user/Private Project"
        let sidecarPath = projectPath + "/.claude/session-sidecar"
        let entryPath = sidecarPath + "/MEMORY.md"
        let recorder = ClaudeCodeDiagnosticRecorder.make(log: log)
        recorder(
            "delete.sidecar.item",
            [
                "session_id": sessionID,
                "project_path": projectPath,
                "sidecar_path": sidecarPath,
                "entry_path": entryPath,
                "item_kind": "regular_file",
                "reason": "unexpected_root_content",
                "depth": "2",
                "recognized": "false",
                "unapproved_field": "secret-value",
            ])

        let output = root.appendingPathComponent("snapshot.jsonl")
        try await log.exportSnapshot(to: output)
        let data = try Data(contentsOf: output)
        let serialized = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(serialized.contains("claude.provider.delete.sidecar.item"))
        XCTAssertTrue(serialized.contains(log.projectToken(for: sessionID)))
        XCTAssertTrue(serialized.contains(log.projectToken(for: projectPath)))
        XCTAssertTrue(serialized.contains(log.projectToken(for: sidecarPath)))
        XCTAssertTrue(serialized.contains(log.projectToken(for: entryPath)))
        XCTAssertTrue(serialized.contains("regular_file"))
        XCTAssertTrue(serialized.contains("unexpected_root_content"))
        XCTAssertTrue(serialized.contains("false"))
        XCTAssertFalse(serialized.contains(sessionID))
        XCTAssertFalse(serialized.contains(projectPath))
        XCTAssertFalse(serialized.contains(entryPath))
        XCTAssertFalse(serialized.contains("secret-value"))
        let entry = try XCTUnwrap(decodeEntries(data).first)
        XCTAssertEqual(entry.fields["depth"], "2")
        XCTAssertNil(entry.fields["unapproved_field"])
    }

    func testOversizedRecordPreservesEarlyMetadataAndWritesOnlyOneLimitMarker() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cap = 512
        let directory = root.appendingPathComponent("logs")
        let log = DiagnosticLog(directoryURL: directory, maximumFileBytes: cap)
        log.record("startup.first", fields: ["sequence": "0"])
        log.record("startup.oversized", fields: ["synthetic": String(repeating: "x", count: cap * 10)])
        for _ in 0..<20 { log.record("startup.afterLimit") }
        let output = root.appendingPathComponent("snapshot.jsonl")
        try await log.exportSnapshot(to: output)
        let data = try Data(contentsOf: output)
        let stored = try Data(contentsOf: directory.appendingPathComponent("startup.jsonl"))
        XCTAssertEqual(data, stored)
        XCTAssertLessThanOrEqual(stored.count, cap)
        XCTAssertEqual(try decodeEntries(data).map(\.event), ["startup.first", "diagnostic.truncated"])
    }

    func testTinyCapsNeverOverflowWhenEvenTheLimitMarkerCannotFit() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for cap in [-1, 0, 64, 128] {
            let directory = root.appendingPathComponent("logs-\(cap)")
            let log = DiagnosticLog(directoryURL: directory, maximumFileBytes: cap)
            log.record("startup.oversized", fields: ["synthetic": String(repeating: "x", count: 1024)])
            log.record("startup.afterLimit")
            let output = root.appendingPathComponent("snapshot-\(cap).jsonl")
            try await log.exportSnapshot(to: output)
            let stored = try Data(contentsOf: directory.appendingPathComponent("startup.jsonl"))
            XCTAssertLessThanOrEqual(stored.count, max(0, cap))
            XCTAssertEqual(stored, try Data(contentsOf: output))
            XCTAssertTrue(try decodeEntries(stored).allSatisfy { $0.event == "diagnostic.truncated" })
        }
    }

    func testCumulativeLimitKeepsEarliestRecordsAndStopsFurtherWrites() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cap = 2048
        let directory = root.appendingPathComponent("logs")
        let log = DiagnosticLog(directoryURL: directory, maximumFileBytes: cap)
        for index in 0..<1000 {
            log.record(
                "startup.step", fields: ["sequence": String(index), "synthetic": String(repeating: "x", count: 32)])
        }
        let output = root.appendingPathComponent("snapshot.jsonl")
        try await log.exportSnapshot(to: output)
        let original = try Data(contentsOf: output)
        let entries = try decodeEntries(original)
        let steps = entries.filter { $0.event == "startup.step" }
        XCTAssertGreaterThan(original.count, cap / 2)
        XCTAssertLessThanOrEqual(original.count, cap)
        XCTAssertGreaterThan(steps.count, 1)
        XCTAssertLessThan(steps.count, 1000)
        XCTAssertEqual(steps.map { $0.fields["sequence"] }, (0..<steps.count).map { Optional(String($0)) })
        XCTAssertLessThanOrEqual(entries.filter { $0.event == "diagnostic.truncated" }.count, 1)
        log.record("startup.afterLimit")
        try await log.exportSnapshot(to: output)
        XCTAssertEqual(try Data(contentsOf: output), original)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("startup.jsonl")), original)
    }

    func testNewRunsRotateOnceAndKeepOnlyCurrentAndPrevious() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("logs")
        let output = root.appendingPathComponent("snapshot.jsonl")
        let first = DiagnosticLog(directoryURL: directory)
        first.record("run.first")
        try await first.exportSnapshot(to: output)
        let firstData = try Data(contentsOf: output)

        let second = DiagnosticLog(directoryURL: directory)
        second.record("run.second")
        try await second.exportSnapshot(to: output)
        second.record("run.secondLater")
        try await second.exportSnapshot(to: output)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("startup.previous.jsonl")), firstData)
        XCTAssertEqual(
            try decodeEntries(Data(contentsOf: output)).map(\.event), ["run.first", "run.second", "run.secondLater"])

        let third = DiagnosticLog(directoryURL: directory)
        third.record("run.third")
        try await third.exportSnapshot(to: output)
        XCTAssertEqual(
            try decodeEntries(Data(contentsOf: output)).map(\.event), ["run.second", "run.secondLater", "run.third"])
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
            ["startup.jsonl", "startup.previous.jsonl"])
    }

    func testSmallerCapBoundsRotatedDataAndSnapshotWithoutSplittingJSONLines() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("logs")
        let output = root.appendingPathComponent("snapshot.jsonl")
        let first = DiagnosticLog(directoryURL: directory, maximumFileBytes: 4096)
        for index in 0..<100 { first.record("run.previous", fields: ["sequence": String(index)]) }
        try await first.exportSnapshot(to: output)
        XCTAssertGreaterThan(try Data(contentsOf: output).count, 512)

        let cap = 512
        let second = DiagnosticLog(directoryURL: directory, maximumFileBytes: cap)
        for index in 0..<100 { second.record("run.current", fields: ["sequence": String(index)]) }
        try await second.exportSnapshot(to: output)
        let current = try Data(contentsOf: directory.appendingPathComponent("startup.jsonl"))
        let previous = try Data(contentsOf: directory.appendingPathComponent("startup.previous.jsonl"))
        let snapshot = try Data(contentsOf: output)
        XCTAssertLessThanOrEqual(current.count, cap)
        XCTAssertLessThanOrEqual(previous.count, cap)
        XCTAssertLessThanOrEqual(snapshot.count, 2 * cap)
        XCTAssertEqual(snapshot, previous + current)
        XCTAssertEqual(try decodeEntries(previous).first?.fields["sequence"], "0")
        XCTAssertFalse(try decodeEntries(snapshot).isEmpty)
    }

    func testStorageAndExportUsePrivatePermissions() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("nested/logs")
        let output = root.appendingPathComponent("snapshot.jsonl")
        let first = DiagnosticLog(directoryURL: directory)
        first.record("run.first")
        try await first.exportSnapshot(to: output)
        let second = DiagnosticLog(directoryURL: directory)
        second.record("run.second")
        try await second.exportSnapshot(to: output)
        XCTAssertEqual(try permissions(at: directory), 0o700)
        for file in ["startup.jsonl", "startup.previous.jsonl"] {
            XCTAssertEqual(try permissions(at: directory.appendingPathComponent(file)), 0o600)
        }
        XCTAssertEqual(try permissions(at: output), 0o600)
    }

    func testInvalidExportParentThrowsAndDoesNotDisableRecording() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let obstacle = root.appendingPathComponent("regular-file")
        try Data("fixture".utf8).write(to: obstacle)
        let log = DiagnosticLog(directoryURL: root.appendingPathComponent("logs"))
        log.record("startup.beforeExport")
        do {
            try await log.exportSnapshot(to: obstacle.appendingPathComponent("snapshot.jsonl"))
            XCTFail("A regular file cannot act as the snapshot parent directory")
        } catch {}
        log.record("startup.afterExportFailure")
        let output = root.appendingPathComponent("snapshot.jsonl")
        try await log.exportSnapshot(to: output)
        XCTAssertEqual(
            try decodeEntries(Data(contentsOf: output)).map(\.event),
            ["startup.beforeExport", "startup.afterExportFailure"])
    }

    func testExportCannotReplaceItsOwnStorage() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("logs")
        let log = DiagnosticLog(directoryURL: directory)
        log.record("startup.beforeExport")
        for file in ["startup.jsonl", "startup.previous.jsonl"] {
            do {
                try await log.exportSnapshot(to: directory.appendingPathComponent(file))
                XCTFail("Export must not overwrite live diagnostic storage")
            } catch {}
        }
        let output = root.appendingPathComponent("snapshot.jsonl")
        try await log.exportSnapshot(to: output)
        XCTAssertEqual(try decodeEntries(Data(contentsOf: output)).map(\.event), ["startup.beforeExport"])
    }

    func testUnavailableStorageDropsRecordsAndReportsFailureOnExport() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let obstacle = root.appendingPathComponent("regular-file")
        try Data("fixture".utf8).write(to: obstacle)
        let log = DiagnosticLog(directoryURL: obstacle.appendingPathComponent("logs"))
        log.record("startup.unavailable")
        XCTAssertEqual(log.projectToken(for: "/synthetic/project").count, 16)
        do {
            try await log.exportSnapshot(to: root.appendingPathComponent("snapshot.jsonl"))
            XCTFail("Unavailable log storage must surface an export error")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: obstacle), Data("fixture".utf8))
    }

    private struct Entry: Decodable {
        let timestamp: String
        let runID: String
        let event: String
        let fields: [String: String]
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SessioXDiagnosticTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func decodeEntries(_ data: Data) throws -> [Entry] {
        try data.split(separator: 0x0A).map { try JSONDecoder().decode(Entry.self, from: Data($0)) }
    }

    private func permissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue) & 0o777
    }
}
