import CodexSessionsCore
import XCTest

final class TranscriptPromptTests: XCTestCase {
    func testUserPromptTextIncludesOnlyUserMessagesInTranscriptOrder() {
        let transcript = Transcript(messages: [
            SessionMessage(id: "user-1", role: .user, text: "  First prompt  "),
            SessionMessage(id: "assistant-1", role: .assistant, text: "Assistant response"),
            SessionMessage(id: "tool-1", role: .tool, text: "Tool output"),
            SessionMessage(id: "user-2", role: .user, text: "Second prompt"),
        ])

        XCTAssertEqual(transcript.userPromptText, "  First prompt  \n\nSecond prompt")
    }

    func testUserPromptTextIsNilWhenThereAreNoNonemptyUserMessages() {
        let transcript = Transcript(messages: [
            SessionMessage(id: "assistant-1", role: .assistant, text: "Assistant response"),
            SessionMessage(id: "user-1", role: .user, text: " \n\t "),
        ])

        XCTAssertNil(transcript.userPromptText)
    }
}
