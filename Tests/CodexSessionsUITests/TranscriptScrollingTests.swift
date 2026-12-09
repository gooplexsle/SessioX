import AppKit
import CodexSessionsCore
import SwiftUI
import XCTest

@testable import CodexSessions

final class TranscriptScrollingTests: XCTestCase {
    @MainActor
    func testCurrentConversationScrollingThroughOfficialAPI() async throws {
        guard ProcessInfo.processInfo.environment["CODEX_SESSIONS_UI_INTEGRATION"] == "1" else {
            throw XCTSkip("Set CODEX_SESSIONS_UI_INTEGRATION=1 to verify scrolling with the selected conversation")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let preferences = try PreferencesFile(url: support.appendingPathComponent("CodexSessions/preferences.json"))
            .load()
        let executable =
            preferences.codexExecutablePath.isEmpty ? "/opt/homebrew/bin/codex" : preferences.codexExecutablePath
        let defaultHome =
            ProcessInfo.processInfo.environment["CODEX_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        let home = preferences.codexHomePath.isEmpty ? defaultHome : preferences.codexHomePath
        let client = AppServerClient(executable: URL(fileURLWithPath: executable), home: URL(fileURLWithPath: home))
        let transcript: Transcript
        do {
            let repository = SessionRepository(client: client)
            let snapshot = try await repository.loadSessions(showSubagents: preferences.showSubagents)
            let session = try XCTUnwrap(
                snapshot.sessions.first { $0.id == preferences.selectedSessionID } ?? snapshot.sessions.first)
            let historyStarted = Date()
            if session.historyMode == "paginated" {
                let page = try await repository.loadTranscriptPage(for: session)
                transcript = Transcript(messages: page.messages, hasEarlierMessages: page.nextCursor != nil)
            } else {
                transcript = try await repository.loadTranscript(for: session, limit: 200)
            }
            print(
                "Official history load: \(transcript.messages.count) visible messages, \(String(format: "%.3f", Date().timeIntervalSince(historyStarted))) seconds"
            )
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
        XCTAssertFalse(transcript.messages.isEmpty)
        try verifyScrolling(messages: transcript.messages, width: 460)
    }

    @MainActor
    func testLongConversationRecyclesRowsDuringRepeatedScrolling() throws {
        let messages = (0..<200).map { index in
            let paragraph = String(
                repeating: "长会话测试包含中文、**强调内容**和 `inline_code`，检查滚动和自动换行。\n\n",
                count: index == 120 ? 800 : index % 7 + 4)
            let code =
                "```swift\n"
                + String(
                    repeating: "let sampleValue = \"literal text with a long code line for horizontal scrolling\"\n",
                    count: index % 12 + 3) + "```\n"
            return SessionMessage(
                id: "scroll-test-\(index)", role: index.isMultiple(of: 2) ? .user : .assistant,
                text: paragraph + code + paragraph)
        }
        try verifyScrolling(messages: messages, width: 700)
    }

    @MainActor
    private func verifyScrolling(messages: [SessionMessage], width: CGFloat) throws {
        _ = NSApplication.shared
        let root = TranscriptConversationView(
            transcript: Transcript(messages: messages), isLoading: false,
            isDemo: false, canLoadEarlier: true, loadEarlier: {}, copy: { _, _ in })
        let initialStarted = Date()
        let host = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        let table = try XCTUnwrap(descendant(NSTableView.self, in: host))
        XCTAssertEqual(table.numberOfRows, messages.count)
        let firstLayoutDuration = Date().timeIntervalSince(initialStarted)
        let realized = (0..<table.numberOfRows).filter { table.rowView(atRow: $0, makeIfNecessary: false) != nil }.count
        let textViews = descendantCount(TranscriptTextView.self, in: host)
        if messages.count >= 20 {
            XCTAssertLessThanOrEqual(realized, 12)
            XCTAssertLessThanOrEqual(textViews, 40)
            XCTAssertLessThan(firstLayoutDuration, 2)
        }
        print(
            "Transcript initial layout: \(messages.count) messages, \(realized) realized rows, \(textViews) text views, \(String(format: "%.2f", firstLayoutDuration)) seconds"
        )
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        let started = Date()
        let last = max(0, messages.count - 1)
        let targets = [
            0, last / 6, last / 3, min(last, messages.count * 3 / 5), last * 5 / 6, last, last / 2, 0, last, 0,
        ]
        for row in targets {
            for _ in 0..<3 {
                table.scrollRowToVisible(row)
                scroll.layoutSubtreeIfNeeded()
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                if NSLocationInRange(row, table.rows(in: scroll.contentView.bounds)) { break }
            }
            let visible = table.rows(in: scroll.contentView.bounds)
            XCTAssertGreaterThan(visible.length, 0)
            if messages.count > 20 { XCTAssertLessThan(visible.length, messages.count) }
            XCTAssertTrue(NSLocationInRange(row, visible))
            XCTAssertNotNil(table.rowView(atRow: row, makeIfNecessary: false))
            XCTAssertTrue(table.frame.height.isFinite)
            for delta: CGFloat in [150, 150, -150, -150] {
                let bounds = scroll.contentView.bounds
                let maximum = max(0, table.frame.height - bounds.height)
                scroll.contentView.scroll(
                    to: NSPoint(x: bounds.origin.x, y: min(maximum, max(0, bounds.origin.y + delta))))
                scroll.reflectScrolledClipView(scroll.contentView)
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.002))
            }
        }
        let duration = Date().timeIntervalSince(started)
        print(
            "Transcript scroll check: \(messages.count) messages, \(targets.count) jumps and \(targets.count * 4) scroll steps, \(String(format: "%.2f", duration)) seconds"
        )
        XCTAssertLessThan(duration, 10)
    }

    @MainActor
    func testThousandMessagesDoNotCreateOffscreenTextViews() throws {
        let messages = (0..<1_000).map { index in
            SessionMessage(id: "message-\(index)", role: .assistant, text: String(repeating: "长会话消息\n", count: 50))
        }
        try verifyScrolling(messages: messages, width: 700)
    }

    @MainActor
    func testPrependingOlderPageKeepsPreviouslyFirstMessageVisible() throws {
        _ = NSApplication.shared
        let messages = (0..<20).map { index in
            SessionMessage(id: "message-\(index)", role: .assistant, text: String(repeating: "历史消息\n", count: 25))
        }
        let root = TranscriptConversationView(
            transcript: Transcript(messages: Array(messages.suffix(10)), hasEarlierMessages: true),
            isLoading: false, isDemo: false, canLoadEarlier: true, loadEarlier: {}, copy: { _, _ in })
        let host = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 700),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let table = try XCTUnwrap(descendant(NSTableView.self, in: host))
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: 1).minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.rootView = TranscriptConversationView(
            transcript: Transcript(messages: messages, hasEarlierMessages: true),
            isLoading: false, isDemo: false, canLoadEarlier: true, loadEarlier: {}, copy: { _, _ in })
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(table.numberOfRows, 21)
        XCTAssertTrue(NSLocationInRange(11, table.rows(in: scroll.contentView.bounds)))
        window.setContentSize(NSSize(width: 460, height: 700))
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(table.frame.height.isFinite)
        XCTAssertLessThanOrEqual(
            (0..<table.numberOfRows).filter { table.rowView(atRow: $0, makeIfNecessary: false) != nil }.count, 12)
    }

    @MainActor
    private func descendantCount<ViewType: NSView>(_ type: ViewType.Type, in view: NSView) -> Int {
        (view is ViewType ? 1 : 0) + view.subviews.reduce(0) { $0 + descendantCount(type, in: $1) }
    }

    @MainActor
    private func descendant<ViewType: NSView>(_ type: ViewType.Type, in view: NSView) -> ViewType? {
        if let match = view as? ViewType { return match }
        for child in view.subviews {
            if let match = descendant(type, in: child) { return match }
        }
        return nil
    }
}
