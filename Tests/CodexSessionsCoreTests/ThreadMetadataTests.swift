import Foundation
import XCTest

@testable import CodexSessionsCore

final class ThreadMetadataTests: XCTestCase {
    func testMetadataReadUsesStableAPIWithoutTurnsAndKeepsUnknownArchiveState() async throws {
        let client = MetadataClient(response: response())

        let metadata = try await SessionRepository(client: client).readThreadMetadata(id: identifier)

        XCTAssertEqual(metadata.id, identifier)
        XCTAssertEqual(metadata.title, "附属会话")
        XCTAssertEqual(metadata.projectPath, ProjectPath.canonical("/tmp/codex-metadata-tests/project"))
        XCTAssertEqual(metadata.createdAt, Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(metadata.updatedAt, Date(timeIntervalSince1970: 2000))
        XCTAssertNil(metadata.isArchived)
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/read"])
        XCTAssertEqual(calls.first?.params, .object(["threadId": .string(identifier), "includeTurns": .bool(false)]))
    }

    func testMetadataReadPreservesProvidedArchiveStateAndTitleFallback() async throws {
        for archived in [true, false] {
            var fields = response()["thread"].object
            fields["name"] = .string(" \t")
            fields["archived"] = .bool(archived)
            let client = MetadataClient(response: .object(["thread": .object(fields)]))

            let metadata = try await SessionRepository(client: client).readThreadMetadata(id: identifier)

            XCTAssertEqual(metadata.title, "首条消息")
            XCTAssertEqual(metadata.isArchived, archived)
        }
    }

    func testMetadataReadRejectsInvalidResponseAndMismatchedIdentifier() async throws {
        var missingPath = response()["thread"].object
        missingPath.removeValue(forKey: "cwd")
        var differentID = response()["thread"].object
        differentID["id"] = .string("019b0000-0000-7000-8000-000000000002")
        let responses: [JSONValue] = [
            .null, .object([:]), .object(["thread": .array([])]),
            .object(["thread": .object(missingPath)]), .object(["thread": .object(differentID)]),
        ]
        for response in responses {
            let client = MetadataClient(response: response)
            do {
                _ = try await SessionRepository(client: client).readThreadMetadata(id: identifier)
                XCTFail("Invalid metadata must not authorize an attached-thread deletion")
            } catch let failure as AppServerFailure {
                XCTAssertFalse(failure.message.isEmpty)
            }
            let calls = await client.calls()
            XCTAssertEqual(calls.map(\.method), ["thread/read"])
        }
    }

    func testMetadataReadRejectsEmptyIdentifierWithoutRequest() async throws {
        for identifier in ["", " \t\n"] {
            let client = MetadataClient(response: response())
            do {
                _ = try await SessionRepository(client: client).readThreadMetadata(id: identifier)
                XCTFail("An explicit metadata identifier is required")
            } catch let failure as AppServerFailure {
                XCTAssertTrue(failure.message.contains("会话 ID"))
            }
            let calls = await client.calls()
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testMetadataReadPropagatesOfficialFailureWithoutFallback() async throws {
        let expected = AppServerFailure(code: -32600, message: "Synthetic metadata unavailable")
        let client = MetadataClient(response: .null, failure: expected)
        do {
            _ = try await SessionRepository(client: client).readThreadMetadata(id: identifier)
            XCTFail("Metadata failures must reach the caller")
        } catch let failure as AppServerFailure {
            XCTAssertEqual(failure.code, expected.code)
            XCTAssertEqual(failure.message, expected.message)
        }
        let calls = await client.calls()
        XCTAssertEqual(calls.map(\.method), ["thread/read"])
    }

    private let identifier = "019b0000-0000-7000-8000-000000000001"

    private func response() -> JSONValue {
        .object([
            "thread": .object([
                "id": .string(identifier), "cwd": .string("/tmp/codex-metadata-tests/project"),
                "name": .string("  附属会话  "), "preview": .string("首条消息"),
                "createdAt": .number(1000), "updatedAt": .number(2000),
            ])
        ])
    }
}

private actor MetadataClient: AppServerRequesting {
    struct Call: Sendable {
        let method: String
        let params: JSONValue
    }

    let response: JSONValue
    let failure: AppServerFailure?
    private var recorded: [Call] = []

    init(response: JSONValue, failure: AppServerFailure? = nil) {
        self.response = response
        self.failure = failure
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        recorded.append(Call(method: method, params: params))
        if let failure { throw failure }
        return response
    }

    func calls() -> [Call] { recorded }
}
