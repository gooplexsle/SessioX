import AppKit
import CodexSessionsCore
import SwiftUI
import Vision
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

    func testAgentIdentityNamesAndSymbolsCoverEveryAgent() {
        let titles = AgentID.allCases.map(AgentSwitcher.title(for:))
        let symbols = AgentID.allCases.map(AgentSwitcher.symbol(for:))

        XCTAssertEqual(titles, [L10n.string("Codex"), L10n.string("Claude Code"), L10n.string("OpenCode")])
        XCTAssertEqual(symbols, ["terminal", "sparkle", "curlybraces"])
        XCTAssertEqual(Set(titles).count, AgentID.allCases.count)
        XCTAssertEqual(Set(symbols).count, AgentID.allCases.count)
    }

    @MainActor
    func testSessionListRendersCurrentAgentIdentity() throws {
        for agent in AgentID.allCases {
            let fixture = try MutationFixture()
            defer { fixture.remove() }

            var preferences = AppPreferences()
            preferences.selectedAgent = agent
            try PreferencesFile(url: fixture.preferencesURL).save(preferences)

            let provider = SessionListIdentityTestProvider(agent: agent)
            let registry = try AgentProviderRegistry(providers: [provider])
            let store = AppStore(
                preferencesURL: fixture.preferencesURL, demo: false, agentProviderRegistry: registry)
            let host = NSHostingView(
                rootView: SessionListView(store: store).frame(width: 720, height: 520))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }

            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: try XCTUnwrap(bitmap.cgImage)).perform([request])
            let renderedText = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            XCTAssertTrue(
                renderedText.contains { $0.localizedCaseInsensitiveContains(AgentSwitcher.title(for: agent)) },
                "Expected the visible session-list header to render \(AgentSwitcher.title(for: agent)); got \(renderedText)"
            )
        }
    }
}

private actor SessionListIdentityTestProvider: AgentSessionProvider {
    nonisolated let descriptor: AgentDescriptor

    init(agent: AgentID) {
        let symbol: String
        switch agent {
        case .codex: symbol = "terminal"
        case .claudeCode: symbol = "sparkle"
        case .openCode: symbol = "curlybraces"
        }
        descriptor = AgentDescriptor(
            id: agent, displayName: agent.displayName, symbol: symbol,
            capabilities: [.readSessions, .viewTranscript, .resume, .archive, .delete])
    }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot {
        _ = showSubagents
        return SessionSnapshot(sessions: [], source: "identity-test")
    }

    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript {
        _ = (session, includeTools, limit)
        return Transcript(messages: [])
    }

    nonisolated func resumeCommand(for session: SessionRecord) -> AgentResumeCommand? {
        _ = session
        return nil
    }
}
