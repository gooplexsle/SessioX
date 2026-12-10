import CodexSessionsCore
import XCTest

@testable import CodexSessions

final class AgentSwitcherTests: XCTestCase {
    func testSelectionBindingForwardsAgentChanges() {
        var selectedAgent = AgentID.codex
        let binding = AgentSwitcher.selectionBinding(
            get: { selectedAgent }, set: { selectedAgent = $0 })

        XCTAssertEqual(binding.wrappedValue, .codex)
        binding.wrappedValue = .claudeCode
        XCTAssertEqual(selectedAgent, .claudeCode)
    }

    func testAgentNamesAreLocalizedForPickerOptions() {
        XCTAssertEqual(AgentSwitcher.title(for: .codex), L10n.string("Codex"))
        XCTAssertEqual(AgentSwitcher.title(for: .claudeCode), L10n.string("Claude Code"))
    }
}
