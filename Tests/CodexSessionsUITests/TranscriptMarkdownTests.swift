import AppKit
import CodexSessionsCore
import SwiftUI
import XCTest

@testable import CodexSessions

final class TranscriptMarkdownTests: XCTestCase {
    @MainActor
    func testHeadingsListsQuotesAndInlineFormattingShareNativeTextStorage() throws {
        let source =
            "# 标题\n\n正文包含 **重点**、`value` 和 [文档](https://example.com)。\n\n- 第一项\n  - 嵌套项\n12. 有序项目\n> 引用内容\n> > 二层引用\n- [x] 已完成\n- [ ] 待处理"
        let view = TranscriptTextView()
        view.setContent(source, style: .body)
        XCTAssertEqual(
            view.string, "标题\n\n正文包含 重点、value 和 文档。\n\n•\t第一项\n•\t嵌套项\n12.\t有序项目\n引用内容\n二层引用\n☑\t已完成\n☐\t待处理")
        let storage = try XCTUnwrap(view.textStorage)

        func attributes(for text: String) throws -> [NSAttributedString.Key: Any] {
            let range = (view.string as NSString).range(of: text)
            XCTAssertNotEqual(range.location, NSNotFound)
            return storage.attributes(at: range.location, effectiveRange: nil)
        }

        let titleFont = try XCTUnwrap(try attributes(for: "标题")[.font] as? NSFont)
        let bodyFont = try XCTUnwrap(try attributes(for: "正文")[.font] as? NSFont)
        XCTAssertGreaterThan(titleFont.pointSize, bodyFont.pointSize)
        XCTAssertTrue(NSFontManager.shared.traits(of: titleFont).contains(.boldFontMask))
        let boldFont = try XCTUnwrap(try attributes(for: "重点")[.font] as? NSFont)
        XCTAssertTrue(NSFontManager.shared.traits(of: boldFont).contains(.boldFontMask))
        XCTAssertNotNil(try attributes(for: "value")[.backgroundColor])
        XCTAssertEqual(try attributes(for: "文档")[.link] as? URL, URL(string: "https://example.com"))
        let firstList = try XCTUnwrap(try attributes(for: "第一项")[.paragraphStyle] as? NSParagraphStyle)
        let nestedList = try XCTUnwrap(try attributes(for: "嵌套项")[.paragraphStyle] as? NSParagraphStyle)
        let numberedList = try XCTUnwrap(try attributes(for: "有序项目")[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertGreaterThan(firstList.headIndent, firstList.firstLineHeadIndent)
        XCTAssertGreaterThan(nestedList.headIndent, firstList.headIndent)
        XCTAssertGreaterThan(numberedList.headIndent, firstList.headIndent)
        let quote = try XCTUnwrap(try attributes(for: "引用内容")[.paragraphStyle] as? NSParagraphStyle)
        let nestedQuote = try XCTUnwrap(try attributes(for: "二层引用")[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(quote.headIndent, 14)
        XCTAssertEqual(nestedQuote.headIndent, 28)
        XCTAssertEqual(try attributes(for: "引用内容")[.foregroundColor] as? NSColor, .secondaryLabelColor)
        XCTAssertGreaterThan(view.measuredSize(proposedWidth: 280).height, 0)
    }

    @MainActor
    func testOrdinarySymbolsAndUnsupportedTablesRemainReadable() {
        let source =
            "#标签保持原样\n价格为 12.5\n1.not-a-list\n---\n| 列名 | 值 |\n| --- | --- |\n| 普通文本 | 10 |\n## 标题 ##\n### 保留 C#"
        let view = TranscriptTextView()
        view.setContent(source, style: .body)
        XCTAssertEqual(
            view.string, "#标签保持原样\n价格为 12.5\n1.not-a-list\n---\n| 列名 | 值 |\n| --- | --- |\n| 普通文本 | 10 |\n标题\n保留 C#")
    }

    @MainActor
    func testMarkdownWithNoRenderedTextFallsBackToOriginalSource() {
        let view = TranscriptTextView()
        for source in ["#", "## ", ">", "#\n>\n\n", "[](https://example.com)", "[\u{200B}](https://example.com)"] {
            view.setContent(source, style: .body)
            XCTAssertEqual(view.string, source)
            XCTAssertGreaterThan(view.measuredSize(proposedWidth: 280).height, 0)
        }
        view.setContent("## 标题\n\n正文 **重点**", style: .body)
        XCTAssertEqual(view.string, "标题\n\n正文 重点")
    }

    @MainActor
    func testImagesWithEmptyOrInvisibleLabelsKeepReadableDescriptions() throws {
        let view = TranscriptTextView()
        let destination = "https://example.com/image.png"
        for label in ["", " ", "\u{200B}\u{FEFF}"] {
            view.setContent("![\(label)](\(destination))", style: .body)
            XCTAssertEqual(view.string, "[图片：\(destination)]")
            let storage = try XCTUnwrap(view.textStorage)
            XCTAssertNil(storage.attribute(.attachment, at: 0, effectiveRange: nil))
            XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))
            XCTAssertGreaterThan(view.measuredSize(proposedWidth: 280).height, 0)
        }
        view.setContent("![示意图](\(destination))", style: .body)
        XCTAssertEqual(view.string, "示意图")
    }

    @MainActor
    func testImageDestinationsAndEmptyLinksDoNotIntroduceClickableURLs() throws {
        let view = TranscriptTextView()
        for destination in ["file:///tmp/synthetic-image.png", "javascript:alert(1)"] {
            view.setContent("![](\(destination))", style: .body)
            XCTAssertEqual(view.string, "[图片：\(destination)]")
            let storage = try XCTUnwrap(view.textStorage)
            XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))
            XCTAssertNil(storage.attribute(.attachment, at: 0, effectiveRange: nil))
        }
        let source = "[](javascript:alert(1))"
        view.setContent(source, style: .body)
        XCTAssertEqual(view.string, source)
        XCTAssertNil(view.textStorage?.attribute(.link, at: 0, effectiveRange: nil))
    }

    @MainActor
    func testMultilineCodeKeepsStructuralMarkersLiteral() throws {
        let source = "前文 `first\n# literal\n> literal quote\n- literal list\nlast` 后文\n\n## 真正标题"
        let view = TranscriptTextView()
        view.setContent(source, style: .body)
        XCTAssertTrue(view.string.contains("# literal"))
        XCTAssertTrue(view.string.contains("> literal quote"))
        XCTAssertTrue(view.string.contains("- literal list"))
        XCTAssertTrue(view.string.hasSuffix("真正标题"))
        XCTAssertFalse(view.string.contains("## 真正标题"))
        let codeRange = (view.string as NSString).range(of: "# literal")
        let codeFont = try XCTUnwrap(
            view.textStorage?.attribute(.font, at: codeRange.location, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(codeFont, NSFont.monospacedSystemFont(ofSize: 12, weight: .regular))

        let unclosed = "`unclosed\n# literal\n> quote\n- item"
        view.setContent(unclosed, style: .body)
        XCTAssertEqual(view.string, unclosed)
    }

    @MainActor
    func testIndentedHeadingsAndQuotesKeepLiteralSymbols() {
        let source = "    # shell comment\n    > literal redirect\n\t## indented comment\n    - nested list\n\n## 标题"
        let view = TranscriptTextView()
        view.setContent(source, style: .body)
        XCTAssertEqual(
            view.string, "    # shell comment\n    > literal redirect\n\t## indented comment\n•\tnested list\n\n标题")
    }

    func testLongFencePreservesShorterFenceInsideCode() {
        let source = "开头\n\n````markdown\n# literal heading\n```swift\nlet value = 1\n```\n````\n\n结尾"
        let blocks = TranscriptMarkdownBlock.parse(source)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertNil(blocks[0].language)
        XCTAssertEqual(blocks[1].language, "markdown")
        XCTAssertEqual(blocks[1].text, "# literal heading\n```swift\nlet value = 1\n```")
        XCTAssertNil(blocks[2].language)
    }

    func testTildeAndUnclosedFencesKeepLiteralCode() {
        let source = "~~~sh\necho '**literal**'\n~~~\n\n```swift\nlet unfinished = true"
        let blocks = TranscriptMarkdownBlock.parse(source)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0].language, "sh")
        XCTAssertEqual(blocks[0].text, "echo '**literal**'")
        XCTAssertEqual(blocks[1].language, "swift")
        XCTAssertEqual(blocks[1].text, "let unfinished = true")
    }

    func testCRLFFencesCloseWithoutChangingCodeContent() {
        for marker in ["```", "~~~"] {
            let source = "\(marker)swift\r\nlet value = 1\r\n\(marker)\r\n正文"
            let blocks = TranscriptMarkdownBlock.parse(source)
            XCTAssertEqual(blocks.count, 2)
            XCTAssertEqual(blocks.first?.language, "swift")
            XCTAssertEqual(blocks.first?.text, "let value = 1\r")
            XCTAssertEqual(blocks.last?.text, "正文")
            XCTAssertNil(blocks.last?.language)
        }
    }

    @MainActor
    func testMessageLayoutsKeepOneTextViewPerBlockAndToolsCollapsed() throws {
        _ = NSApplication.shared
        let question = SessionMessage(
            id: "presentation-user", role: .user, text: "帮我看一下这段会话的加载方式，重点说明 **读取历史** 和 `继续会话`。")
        let answer = SessionMessage(
            id: "presentation-assistant", role: .assistant,
            text: #"""
                ## 会话读取

                历史按需分批加载，点击项目后可以直接查看消息。较长的内容支持逐步展开，原文仍可完整复制。

                - **项目**：按照工作目录分组。
                - **消息**：标题、列表和链接保持易读。
                  - 嵌套条目会缩进，长文本自动换行，继续阅读时不需要来回横向移动。

                1. 选择项目中的会话。
                2. 查看最近内容，必要时加载更早的记录。

                > 这里是引用：状态只代表当前连接的服务，不能据此推断其他终端是否正在运行。

                ### 继续会话

                ```sh
                codex resume example-session --cd /path/to/project
                echo "a deliberately long code line that remains horizontally scrollable without wrapping the command"
                ```

                可以阅读 [官方文档](https://developers.openai.com/codex/) 了解参数。`--cd` 表示会话的工作目录。

                - [x] 保留完整原文
                - [ ] 按需展开更多内容
                """#)
        let tool = SessionMessage(
            id: "presentation-tool", role: .tool, text: "执行结果默认折叠，不占据正文的阅读区域。", kind: "commandExecution")

        for width: CGFloat in [700, 460] {
            let root = VStack(alignment: .leading, spacing: 24) {
                MessageView(message: question, copy: { _, _ in })
                MessageView(message: answer, copy: { _, _ in })
                MessageView(message: tool, copy: { _, _ in })
            }
            .padding(24)
            .frame(width: width, height: 1_050, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: 1_050),
                styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            let textViews = descendants(in: host)
            XCTAssertEqual(textViews.count, 4)
            XCTAssertFalse(textViews.contains { $0.string == tool.text })
            XCTAssertTrue(textViews.allSatisfy { $0.frame.height.isFinite && $0.frame.height > 0 })
            if let directory = ProcessInfo.processInfo.environment["CODEX_SESSIONS_PRESENTATION_SNAPSHOTS"] {
                let folder = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try data.write(to: folder.appendingPathComponent("messages-\(Int(width)).png"))
            }
        }
    }

    @MainActor
    private func descendants(in view: NSView) -> [TranscriptTextView] {
        let matches = view.subviews.flatMap { descendants(in: $0) }
        return (view as? TranscriptTextView).map { [$0] + matches } ?? matches
    }
}
