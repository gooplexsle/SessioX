import Foundation
import XCTest

@testable import CodexSessionsCore

final class EmptyMessageMappingTests: XCTestCase {
    func testWhitespaceAndInvisibleOnlyMessagesAreOmitted() {
        let sources = [
            "", " \t\r\n", "\u{00A0}\u{2007}\u{202F}\u{3000}",
            "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}\u{FE0F}",
            "\u{0000}\u{0007}\u{001B}\u{007F}", " \u{200B}\n\u{FEFF}\t",
        ]
        for source in sources {
            for includeTools in [false, true] {
                XCTAssertNil(CodexAPIMapper.message(agentItem(source), timestamp: nil, includeTools: includeTools))
                XCTAssertNil(CodexAPIMapper.message(userItem(source), timestamp: nil, includeTools: includeTools))
            }
        }
    }

    func testVisibleUnicodeAndFormattingCharactersPreserveTheOriginalSource() throws {
        let sources = ["\n \u{200B}中文\u{FEFF} \r\n", "👨‍👩‍👧‍👦", "می\u{200C}روم", "❤️", "\u{202E}abc\u{202C}"]
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        for source in sources {
            let assistant = try XCTUnwrap(
                CodexAPIMapper.message(agentItem(source), timestamp: timestamp, includeTools: false))
            XCTAssertEqual(assistant.text, source)
            XCTAssertEqual(assistant.role, .assistant)
            XCTAssertEqual(assistant.kind, "commentary")
            XCTAssertEqual(assistant.timestamp, timestamp)
            let user = try XCTUnwrap(
                CodexAPIMapper.message(userItem(source), timestamp: timestamp, includeTools: false))
            XCTAssertEqual(user.text, source)
            XCTAssertEqual(user.role, .user)
        }
    }

    func testAttachmentOnlyUserMessagesKeepVisibleDescriptions() throws {
        for (kind, description) in [("image", "[图片附件]"), ("localImage", "[图片附件]"), ("audio", "[音频附件]")] {
            let item: JSONValue = .object([
                "type": .string("userMessage"), "id": .string("attachment"),
                "content": .array([.object(["type": .string(kind)])]),
            ])
            let message = try XCTUnwrap(CodexAPIMapper.message(item, timestamp: nil, includeTools: false))
            XCTAssertEqual(message.text, description)
            XCTAssertEqual(message.role, .user)
        }
        let mixed: JSONValue = .object([
            "type": .string("userMessage"), "id": .string("mixed-attachment"),
            "content": .array([
                .object(["type": .string("text"), "text": .string(" \n\u{200B}")]),
                .object(["type": .string("image")]),
            ]),
        ])
        XCTAssertEqual(CodexAPIMapper.message(mixed, timestamp: nil, includeTools: false)?.text, " \n\u{200B}\n[图片附件]")
    }

    func testMarkdownSourcesRemainAvailableForRenderingFallbacks() {
        for source in ["#", ">", "[](https://example.com)", "![](https://example.com/image.png)"] {
            XCTAssertEqual(CodexAPIMapper.message(agentItem(source), timestamp: nil, includeTools: false)?.text, source)
            XCTAssertEqual(CodexAPIMapper.message(userItem(source), timestamp: nil, includeTools: false)?.text, source)
        }
    }

    func testToolAndInternalItemsDoNotBecomeAssistantMessages() throws {
        let tool: JSONValue = .object([
            "type": .string("commandExecution"), "id": .string("tool"), "command": .string("pwd"),
        ])
        XCTAssertNil(CodexAPIMapper.message(tool, timestamp: nil, includeTools: false))
        let message = try XCTUnwrap(CodexAPIMapper.message(tool, timestamp: nil, includeTools: true))
        XCTAssertEqual(message.role, .tool)
        XCTAssertEqual(message.text, "pwd")
        let reasoning: JSONValue = .object([
            "type": .string("reasoning"), "id": .string("internal"), "text": .string("internal"),
        ])
        XCTAssertNil(CodexAPIMapper.message(reasoning, timestamp: nil, includeTools: true))
    }

    private func agentItem(_ text: String) -> JSONValue {
        .object([
            "type": .string("agentMessage"), "id": .string("assistant"), "text": .string(text),
            "phase": .string("commentary"),
        ])
    }

    private func userItem(_ text: String) -> JSONValue {
        .object([
            "type": .string("userMessage"), "id": .string("user"),
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
        ])
    }
}
