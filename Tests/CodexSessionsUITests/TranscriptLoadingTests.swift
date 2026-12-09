import CodexSessionsCore
import Foundation
import XCTest

@testable import CodexSessions

final class TranscriptLoadingTests: XCTestCase {
    @MainActor
    func testInitialPageCacheAndEarlierCursorAvoidRepeatedFetches() async throws {
        let client = TranscriptClient([
            page(["newest", "middle"], cursor: "older"), page(["middle", "oldest"]), page(["other"]),
        ])
        let store = makeStore(client)
        let first = session("first")
        let second = session("second")
        store.sessions = [first, second]
        store.selectedSessionID = first.id
        await store.loadTranscript()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["middle", "newest"])
        XCTAssertTrue(store.canLoadEarlierMessages)
        await store.loadEarlierMessages()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["oldest", "middle", "newest"])
        XCTAssertFalse(store.canLoadEarlierMessages)
        store.selectedSessionID = second.id
        await store.loadTranscript()
        store.selectedSessionID = first.id
        await store.loadTranscript()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["oldest", "middle", "newest"])
        let calls = await client.calls()
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(calls[1]["cursor"], .string("older"))
        XCTAssertEqual(calls[0]["limit"], .number(100))
    }

    @MainActor
    func testEmptyPageRetainsEarlierCursorAndRejectsCursorCycles() async {
        let client = TranscriptClient([
            page([], cursor: "first"), page(["older"], cursor: "second"), page(["invalid"], cursor: "first"),
        ])
        let store = makeStore(client)
        store.sessions = [session("one")]
        store.selectedSessionID = "one"
        await store.loadTranscript()
        XCTAssertTrue(store.transcript.messages.isEmpty)
        XCTAssertTrue(store.canLoadEarlierMessages)
        await store.loadEarlierMessages()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["older"])
        await store.loadEarlierMessages()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["older"])
        XCTAssertTrue(store.errorMessage?.contains("重复") == true)
    }

    @MainActor
    func testExplicitRefreshKeepsVisibleMessagesUntilReplacementArrives() async {
        let client = TranscriptClient([page(["old"]), page(["replacement"])], delayedCall: 2)
        let store = makeStore(client)
        store.sessions = [session("one")]
        store.selectedSessionID = "one"
        await store.loadTranscript()
        let refresh = Task { await store.loadTranscript(forceRefresh: true) }
        await client.waitForDelayedRequest()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["old"])
        XCTAssertTrue(store.isLoadingTranscript)
        await client.releaseDelayedRequest()
        await refresh.value
        XCTAssertEqual(store.transcript.messages.map(\.id), ["replacement"])
    }

    @MainActor
    func testChangingSelectionCancelsOldRequestAndDoesNotPublishItsResult() async {
        let client = TranscriptClient([page(["stale"]), page(["current"])], delayedCall: 1)
        let store = makeStore(client)
        store.sessions = [session("first"), session("second")]
        store.selectedSessionID = "first"
        let first = Task { await store.loadTranscript() }
        await client.waitForDelayedRequest()
        store.selectedSessionID = "second"
        await store.loadTranscript()
        await client.releaseDelayedRequest()
        await first.value
        XCTAssertEqual(store.transcript.messages.map(\.id), ["current"])
        let cancelled = await client.sawCancellation
        XCTAssertTrue(cancelled)
    }

    @MainActor
    func testToolFilterHasSeparateCacheAndExplicitRefreshBypassesCache() async {
        let client = TranscriptClient([page(["plain"]), page(["with-tools"]), page(["fresh"])])
        let store = makeStore(client)
        store.sessions = [session("one")]
        store.selectedSessionID = "one"
        await store.loadTranscript()
        store.includeTools = true
        await store.loadTranscript()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["with-tools"])
        store.includeTools = false
        await store.loadTranscript()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["plain"])
        await store.loadTranscript(forceRefresh: true)
        XCTAssertEqual(store.transcript.messages.map(\.id), ["fresh"])
        let calls = await client.calls()
        XCTAssertEqual(calls.count, 3)
    }

    @MainActor
    func testFailedHistoryRefreshPreservesCurrentPageAndEarlierCursor() async {
        let record = session("one")
        let thread: JSONValue = .object([
            "id": .string(record.id), "cwd": .string(record.projectPath), "name": .string(record.title),
            "createdAt": .number(1), "updatedAt": .number(2), "historyMode": .string("paginated"),
        ])
        let client = TranscriptClient([
            page(["latest"], cursor: "older"),
            .object(["data": .array([thread]), "nextCursor": .null]),
            .object(["data": .array([]), "nextCursor": .null]),
            .object(["testFailure": .bool(true)]),
            page(["earliest"]),
        ])
        let store = makeStore(client)
        store.sessions = [record]
        store.selectedSessionID = record.id
        await store.loadTranscript()
        await store.refresh()
        await store.loadTranscript()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["latest"])
        XCTAssertFalse(store.transcript.warnings.isEmpty)
        XCTAssertTrue(store.canLoadEarlierMessages)
        await store.loadEarlierMessages()
        XCTAssertEqual(store.transcript.messages.map(\.id), ["earliest", "latest"])
        XCTAssertFalse(store.canLoadEarlierMessages)
        let calls = await client.calls()
        XCTAssertEqual(calls.last?["cursor"], .string("older"))
    }

    func testMemoryCacheEvictsByRecencyBytesAndChangedSessionMetadata() {
        var cache = TranscriptCache(maximumEntries: 2, maximumBytes: 10)
        let first = session("first")
        let second = session("second")
        let third = session("third")
        let firstKey = TranscriptCacheKey(sessionID: first.id, includeTools: false)
        let secondKey = TranscriptCacheKey(sessionID: second.id, includeTools: false)
        let thirdKey = TranscriptCacheKey(sessionID: third.id, includeTools: false)
        func value(_ record: SessionRecord, _ text: String) -> CachedTranscript {
            CachedTranscript(
                session: record,
                transcript: Transcript(messages: [SessionMessage(id: record.id, role: .assistant, text: text)]))
        }
        cache.insert(value(first, "1234"), for: firstKey)
        cache.insert(value(second, "1234"), for: secondKey)
        XCTAssertNotNil(cache.value(for: firstKey, session: first))
        cache.insert(value(third, "1234"), for: thirdKey)
        XCTAssertNil(cache.value(for: secondKey, session: second))
        XCTAssertEqual(cache.byteCount, 8)
        cache.insert(value(third, "123456789"), for: thirdKey)
        XCTAssertNil(cache.value(for: firstKey, session: first))
        XCTAssertEqual(cache.byteCount, 9)
        var changed = third
        changed.updatedAt = changed.updatedAt.addingTimeInterval(1)
        XCTAssertNil(cache.value(for: thirdKey, session: changed))
        XCTAssertEqual(cache.byteCount, 0)
    }

    @MainActor
    private func makeStore(_ client: TranscriptClient) -> AppStore {
        AppStore(
            repository: SessionRepository(client: client),
            preferencesURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "TranscriptTest-\(UUID().uuidString).json"), demo: false)
    }

    private func session(_ identifier: String) -> SessionRecord {
        SessionRecord(
            id: identifier, projectPath: "/tmp", title: identifier, createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2), historyMode: "paginated")
    }

    private func page(_ identifiers: [String], cursor: String? = nil) -> JSONValue {
        .object([
            "data": .array(
                identifiers.map { identifier in
                    .object([
                        "item": .object([
                            "id": .string(identifier), "type": .string("agentMessage"), "text": .string(identifier),
                        ])
                    ])
                }), "nextCursor": cursor.map(JSONValue.string) ?? .null,
        ])
    }
}

private actor TranscriptClient: AppServerRequesting {
    private var responses: [JSONValue]
    private var parameters: [JSONValue] = []
    private let delayedCall: Int?
    private var delayed: CheckedContinuation<Void, Never>?
    private var delayReady: CheckedContinuation<Void, Never>?
    private var hasDelayed = false
    private(set) var sawCancellation = false

    init(_ responses: [JSONValue], delayedCall: Int? = nil) {
        self.responses = responses
        self.delayedCall = delayedCall
    }

    func request(method: String, params: JSONValue) async throws -> JSONValue {
        guard ["thread/items/list", "thread/list"].contains(method), !responses.isEmpty else {
            throw AppServerFailure(message: "Unexpected request")
        }
        parameters.append(params)
        let response = responses.removeFirst()
        if response["testFailure"] == .bool(true) { throw AppServerFailure(message: "History request failed") }
        if parameters.count == delayedCall {
            hasDelayed = true
            delayReady?.resume()
            delayReady = nil
            await withCheckedContinuation { delayed = $0 }
            sawCancellation = Task.isCancelled
            try Task.checkCancellation()
        }
        return response
    }

    func calls() -> [JSONValue] { parameters }

    func waitForDelayedRequest() async {
        if hasDelayed { return }
        await withCheckedContinuation { delayReady = $0 }
    }

    func releaseDelayedRequest() {
        delayed?.resume()
        delayed = nil
    }
}
