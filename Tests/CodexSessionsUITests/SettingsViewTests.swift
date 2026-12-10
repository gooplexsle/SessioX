import AppKit
import SwiftUI
import XCTest

@testable import CodexSessions

final class SettingsViewTests: XCTestCase {
    @MainActor
    func testLanguagePickerIsVisibleInDefaultSettingsWindow() throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let store = fixture.store(MutationClient([]))
        let host = NSHostingView(rootView: SettingsView(store: store))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 660),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        host.layoutSubtreeIfNeeded()
        let popups = descendants(in: host).compactMap { $0 as? NSPopUpButton }
            .map { ($0, $0.convert($0.bounds, to: host)) }
            .sorted { $0.1.minY < $1.1.minY }
        let languageControl = try XCTUnwrap(popups.first)
        let visibleViewportHeight =
            host.subviews
            .compactMap { $0 as? NSScrollView }
            .first?.contentView.bounds.height ?? host.bounds.height

        // The language picker is the first picker in the form and must be in
        // the initial, visible scroll viewport of the default settings window.
        XCTAssertGreaterThanOrEqual(popups.count, 2)
        XCTAssertGreaterThan(languageControl.1.maxY, 0)
        XCTAssertLessThan(languageControl.1.minY, visibleViewportHeight)
        XCTAssertFalse(languageControl.0.isHidden)
    }

    @MainActor
    private func descendants(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(in: $0) }
    }
}
