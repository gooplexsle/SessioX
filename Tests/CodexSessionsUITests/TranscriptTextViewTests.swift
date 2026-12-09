import AppKit
import XCTest

@testable import CodexSessions

final class TranscriptTextViewTests: XCTestCase {
    @MainActor
    func testLongUnicodeMessagesExpandInCharacterSafeSteps() {
        let source = String(repeating: "👨‍👩‍👧‍👦e\u{301}中文内容\n", count: 2_000)
        let initial = MessagePresentation.visibleText(source, limit: MessagePresentation.initialCharacterCount)
        let expanded = MessagePresentation.visibleText(source, limit: MessagePresentation.initialCharacterCount * 2)
        XCTAssertEqual(initial.count, 6_000)
        XCTAssertEqual(expanded.count, 12_000)
        XCTAssertTrue(source.hasPrefix(initial))
        XCTAssertTrue(source.hasPrefix(expanded))
        let view = TranscriptTextView()
        view.setContent(initial, style: .body)
        let initialSize = view.measuredSize(proposedWidth: 400)
        view.setContent(expanded, style: .body)
        XCTAssertGreaterThan(view.measuredSize(proposedWidth: 400).height, initialSize.height)
        XCTAssertEqual(view.string, expanded)
        XCTAssertGreaterThan(source.count, expanded.count)
    }
    @MainActor
    func testRepeatedContentKeepsTextSelectionAndStorage() {
        let view = TranscriptTextView()
        let source = "**标题**：包含 `code` 和 [链接](https://example.com) 的中文内容。"
        view.setContent(source, style: .body)
        view.setSelectedRange(NSRange(location: 0, length: 2))
        var edits = 0
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: view.textStorage, queue: nil
        ) { _ in edits += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        for _ in 0..<100 { view.setContent(source, style: .body) }
        XCTAssertEqual(edits, 0)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 2))
        XCTAssertTrue(view.isSelectable)
        XCTAssertFalse(view.isEditable)
        XCTAssertEqual(view.string, "标题：包含 code 和 链接 的中文内容。")
    }

    @MainActor
    func testAppearanceChangesKeepDynamicColorsSelectionAndMeasuredSizes() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        window.contentView = container
        let body = TranscriptTextView()
        let code = TranscriptTextView()
        let tool = TranscriptTextView()
        let sources: [(TranscriptTextView, String, TranscriptTextStyle)] = [
            (
                body,
                String(repeating: "Body **bold** `inline code` [link](https://example.com)\n> Quote\n", count: 100),
                .body
            ),
            (code, String(repeating: "let value = \"literal **code**\"\n", count: 50), .code),
            (tool, String(repeating: "Tool output: status=ready\n", count: 50), .tool),
        ]
        for (view, source, style) in sources {
            container.addSubview(view)
            view.setContent(source, style: style)
            view.setSelectedRange(NSRange(location: 0, length: 4))
        }
        let expectedStrings = sources.map { $0.0.string }
        let expectedSizes = sources.map {
            [$0.0.measuredSize(proposedWidth: 700), $0.0.measuredSize(proposedWidth: 280)]
        }
        var storageEdits = 0
        let observers = sources.map { view, _, _ in
            NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification,
                object: view.textStorage, queue: nil
            ) { _ in storageEdits += 1 }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }
        var foregroundComponents: [CGFloat] = []

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            window.appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            for (index, item) in sources.enumerated() {
                let (view, source, style) = item
                view.setContent(source, style: style)
                XCTAssertEqual(view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), appearanceName)
                XCTAssertEqual(view.string, expectedStrings[index])
                XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 4))
                XCTAssertEqual(view.measuredSize(proposedWidth: 700), expectedSizes[index][0])
                XCTAssertEqual(view.measuredSize(proposedWidth: 280), expectedSizes[index][1])
                let foreground = try XCTUnwrap(
                    view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
                XCTAssertEqual(try resolvedColor(foreground, for: view), try resolvedColor(.labelColor, for: view))
            }
            let storage = try XCTUnwrap(body.textStorage)
            let quoteRange = (body.string as NSString).range(of: "Quote")
            let inlineRange = (body.string as NSString).range(of: "inline code")
            let quoteColor = try XCTUnwrap(
                storage.attribute(.foregroundColor, at: quoteRange.location, effectiveRange: nil) as? NSColor)
            let inlineBackground = try XCTUnwrap(
                storage.attribute(.backgroundColor, at: inlineRange.location, effectiveRange: nil) as? NSColor)
            let linkColor = try XCTUnwrap(body.linkTextAttributes?[.foregroundColor] as? NSColor)
            let selectedForeground = try XCTUnwrap(body.selectedTextAttributes[.foregroundColor] as? NSColor)
            let selectedBackground = try XCTUnwrap(body.selectedTextAttributes[.backgroundColor] as? NSColor)
            XCTAssertEqual(try resolvedColor(quoteColor, for: body), try resolvedColor(.secondaryLabelColor, for: body))
            XCTAssertEqual(
                try resolvedColor(inlineBackground, for: body), try resolvedColor(.controlBackgroundColor, for: body))
            XCTAssertEqual(try resolvedColor(linkColor, for: body), try resolvedColor(.linkColor, for: body))
            XCTAssertEqual(
                try resolvedColor(selectedForeground, for: body), try resolvedColor(.selectedTextColor, for: body))
            XCTAssertEqual(
                try resolvedColor(selectedBackground, for: body),
                try resolvedColor(.selectedTextBackgroundColor, for: body))
            let foreground = try XCTUnwrap(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
            foregroundComponents.append(try resolvedColor(foreground, for: body).redComponent)
        }

        XCTAssertGreaterThan(foregroundComponents[1], foregroundComponents[0])
        XCTAssertEqual(foregroundComponents[0], foregroundComponents[2])
        XCTAssertEqual(storageEdits, 0)
    }

    @MainActor
    func testLongTranscriptHasStableHeightAcrossRepeatedLayoutAndResize() {
        let view = TranscriptTextView()
        view.setContent(String(repeating: "这是一段较长的会话内容，用于检查自动换行和布局。\n\n", count: 500), style: .body)
        let wide = view.measuredSize(proposedWidth: 700)
        let narrow = view.measuredSize(proposedWidth: 280)
        XCTAssertTrue(wide.height.isFinite)
        XCTAssertGreaterThan(narrow.height, wide.height)
        for _ in 0..<100 {
            view.setFrameSize(narrow)
            XCTAssertEqual(view.measuredSize(proposedWidth: 700), wide)
            XCTAssertEqual(view.textContainer?.size.width, 280)
            view.setFrameSize(wide)
            XCTAssertEqual(view.measuredSize(proposedWidth: 280), narrow)
            XCTAssertEqual(view.textContainer?.size.width, 700)
        }
    }

    @MainActor
    func testCodeKeepsLiteralTextAndFitsLongLines() {
        let view = TranscriptTextView()
        let source = "let value = \"**literal**\"\n" + String(repeating: "wide_column ", count: 80)
        view.setContent(source, style: .code)
        let size = view.measuredSize(proposedWidth: nil)
        XCTAssertEqual(view.string, source)
        XCTAssertGreaterThan(size.width, 700)
        XCTAssertLessThan(size.height, 100)
        XCTAssertEqual(view.measuredSize(proposedWidth: 280), size)
        view.setFrameSize(NSSize(width: 280, height: size.height))
        XCTAssertEqual(view.textContainer?.size.width, size.width)
    }

    @MainActor
    private func resolvedColor(_ color: NSColor, for view: NSView) throws -> NSColor {
        var resolved: NSColor?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.deviceRGB)
        }
        return try XCTUnwrap(resolved)
    }
}
