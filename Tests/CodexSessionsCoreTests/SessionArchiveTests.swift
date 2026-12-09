import Foundation
import XCTest

@testable import CodexSessionsCore

final class SessionArchiveTests: XCTestCase {
    func testArchiveUsesOfficialAPIAndAcceptsEmptyObjectResponse() async throws {
        let client = ArchiveScriptedClient(response: .object([:]))
        try await SessionRepository(client: client).archiveSession(id: "selected-session")
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.map(\.method), ["thread/archive"])
        XCTAssertEqual(calls.first?.params, .object(["threadId": .string("selected-session")]))
    }

    func testUnarchiveUsesOfficialAPIAndMapsReturnedThread() async throws {
        let client = ArchiveScriptedClient(response: .object(["thread": thread("selected-session")]))
        let session = try await SessionRepository(client: client).unarchiveSession(id: "selected-session")
        XCTAssertEqual(session.id, "selected-session")
        XCTAssertEqual(session.projectPath, ProjectPath.canonical("/tmp/codex-archive-tests/project"))
        XCTAssertEqual(session.title, "已恢复会话")
        XCTAssertEqual(session.preview, "首条消息")
        XCTAssertEqual(session.createdAt, Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(session.updatedAt, Date(timeIntervalSince1970: 2000))
        XCTAssertEqual(session.model, "test-model")
        XCTAssertEqual(session.branch, "feature/archive")
        XCTAssertEqual(session.runtimeStatus, .notLoaded)
        XCTAssertEqual(session.historyMode, "paginated")
        XCTAssertFalse(session.isArchived)
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.map(\.method), ["thread/unarchive"])
        XCTAssertEqual(calls.first?.params, .object(["threadId": .string("selected-session")]))
    }

    func testArchiveAndUnarchiveRejectEmptyIdentifiersWithoutRequests() async throws {
        for identifier in ["", " \t\n"] {
            for archive in [true, false] {
                let client = ArchiveScriptedClient(response: .object([:]))
                let repository = SessionRepository(client: client)
                do {
                    if archive {
                        try await repository.archiveSession(id: identifier)
                    } else {
                        _ = try await repository.unarchiveSession(id: identifier)
                    }
                    XCTFail("Archive changes require an explicit session identifier")
                } catch let error as AppServerFailure {
                    XCTAssertTrue(error.message.contains("会话 ID"))
                }
                let calls = await client.recordedCalls()
                XCTAssertTrue(calls.isEmpty)
            }
        }
    }

    func testArchiveAndUnarchivePropagateOfficialErrorsWithoutRetryOrFallback() async throws {
        for archive in [true, false] {
            for code in [-32601, -32600, -32000] {
                let expected = AppServerFailure(code: code, message: "Archive change is unavailable for this thread")
                let client = ArchiveScriptedClient(failure: expected)
                let repository = SessionRepository(client: client)
                do {
                    if archive {
                        try await repository.archiveSession(id: "selected-session")
                    } else {
                        _ = try await repository.unarchiveSession(id: "selected-session")
                    }
                    XCTFail("Official archive failures must reach the caller")
                } catch let error as AppServerFailure {
                    XCTAssertEqual(error.code, expected.code)
                    XCTAssertEqual(error.message, expected.message)
                }
                let calls = await client.recordedCalls()
                XCTAssertEqual(calls.map(\.method), [archive ? "thread/archive" : "thread/unarchive"])
                XCTAssertEqual(calls.first?.params, .object(["threadId": .string("selected-session")]))
            }
        }
    }

    func testArchiveRejectsMalformedResponses() async throws {
        let responses: [JSONValue] = [.null, .array([]), .string("archived"), .bool(true), .number(1)]
        for response in responses {
            let client = ArchiveScriptedClient(response: response)
            do {
                try await SessionRepository(client: client).archiveSession(id: "selected-session")
                XCTFail("A malformed response must not confirm archival")
            } catch let error as AppServerFailure {
                XCTAssertTrue(error.message.contains("无法确认归档结果"))
            }
            let calls = await client.recordedCalls()
            XCTAssertEqual(calls.map(\.method), ["thread/archive"])
        }
    }

    func testUnarchiveRejectsMalformedResponseEnvelopes() async throws {
        let responses: [JSONValue] = [
            .null, .array([]), .string("unarchived"), .bool(true), .number(1), .object([:]),
            .object(["thread": .null]), .object(["thread": .array([])]),
            .object(["thread": .string("selected-session")]),
        ]
        for response in responses {
            let client = ArchiveScriptedClient(response: response)
            do {
                _ = try await SessionRepository(client: client).unarchiveSession(id: "selected-session")
                XCTFail("A malformed response must not confirm restoration")
            } catch let error as AppServerFailure {
                XCTAssertTrue(error.message.contains("无法确认取消归档结果"))
            }
            let calls = await client.recordedCalls()
            XCTAssertEqual(calls.map(\.method), ["thread/unarchive"])
        }
    }

    func testUnarchiveRejectsThreadsWithMissingRequiredFields() async throws {
        for field in ["id", "cwd", "createdAt", "updatedAt"] {
            var fields = thread("selected-session").object
            fields.removeValue(forKey: field)
            let client = ArchiveScriptedClient(response: .object(["thread": .object(fields)]))
            do {
                _ = try await SessionRepository(client: client).unarchiveSession(id: "selected-session")
                XCTFail("A restored thread must contain its required public fields")
            } catch let error as AppServerFailure {
                XCTAssertTrue(error.message.contains("缺少必要字段"))
            }
            let calls = await client.recordedCalls()
            XCTAssertEqual(calls.map(\.method), ["thread/unarchive"])
        }
    }

    func testUnarchiveRejectsDifferentThreadIdentifier() async throws {
        let client = ArchiveScriptedClient(response: .object(["thread": thread("different-session")]))
        do {
            _ = try await SessionRepository(client: client).unarchiveSession(id: "selected-session")
            XCTFail("The restored thread must match the requested identifier")
        } catch let error as AppServerFailure {
            XCTAssertTrue(error.message.contains("会话 ID 与请求不一致"))
        }
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.map(\.method), ["thread/unarchive"])
    }

    private func thread(_ identifier: String) -> JSONValue {
        .object([
            "id": .string(identifier), "cwd": .string("/tmp/codex-archive-tests/project"),
            "name": .string("  已恢复会话  "), "preview": .string("首条消息"),
            "createdAt": .number(1000), "updatedAt": .number(2000), "model": .string("test-model"),
            "gitInfo": .object(["branch": .string("feature/archive")]), "source": .string("cli"),
            "historyMode": .string("paginated"), "status": .object(["type": .string("notLoaded")]),
        ])
    }
}

private actor ArchiveScriptedClient: AppServerRequesting {
    struct Call: Sendable {
        let method: String
        let params: JSONValue
    }

    private let response: JSONValue
    private let failure: AppServerFailure?
    private var calls: [Call] = []

    init(response: JSONValue) {
        self.response = response
        self.failure = nil
    }

    init(failure: AppServerFailure) {
        self.response = .null
        self.failure = failure
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        calls.append(Call(method: method, params: params))
        if let failure { throw failure }
        return response
    }

    func recordedCalls() -> [Call] { calls }
}
