import CodexSessionsCore
import SwiftUI

struct AgentSwitcher: View {
    @ObservedObject var store: AppStore
    var showsCurrentAgent = false

    var body: some View {
        Picker(selection: selectionBinding) {
            ForEach(AgentID.allCases, id: \.self) { agent in
                Text(Self.title(for: agent)).tag(agent)
            }
        } label: {
            if showsCurrentAgent {
                Label(Self.title(for: store.selectedAgent), systemImage: Self.symbol(for: store.selectedAgent))
            } else {
                Text(L10n.string("Agent"))
            }
        }
        .accessibilityLabel(L10n.string("Agent"))
        .accessibilityValue(Self.title(for: store.selectedAgent))
        .accessibilityIdentifier(showsCurrentAgent ? "toolbar-agent-switcher" : "agent-switcher")
        .help(L10n.string("Agent"))
    }

    private var selectionBinding: Binding<AgentID> {
        Self.selectionBinding(get: { store.selectedAgent }, set: store.selectAgent)
    }

    static func selectionBinding(get: @escaping () -> AgentID, set: @escaping (AgentID) -> Void) -> Binding<AgentID> {
        Binding(get: get, set: set)
    }

    static func title(for agent: AgentID) -> String {
        switch agent {
        case .codex: L10n.string("Codex")
        case .claudeCode: L10n.string("Claude Code")
        case .openCode: L10n.string("OpenCode")
        }
    }

    static func symbol(for agent: AgentID) -> String {
        switch agent {
        case .codex: "terminal"
        case .claudeCode: "sparkle"
        case .openCode: "curlybraces"
        }
    }
}
