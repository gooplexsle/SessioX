import AppKit
import CodexSessionsCore
import SwiftUI
import XCTest

@testable import CodexSessions

final class DeletionFailurePresentationTests: XCTestCase {
    @MainActor
    func testLongFailureMessageScrollsWhileDismissButtonRemainsVisible() async throws {
        _ = NSApplication.shared
        NSApplication.shared.accessibilitySetValue(
            true, forAttribute: NSAccessibility.Attribute(rawValue: "AXManualAccessibility"))
        NSApplication.shared.accessibilitySetValue(
            true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let previousLanguage = L10n.language
        L10n.setLanguage(.simplifiedChinese)
        defer { L10n.setLanguage(previousLanguage) }

        let errorLine = "OpenCode 会话删除失败：无法删除此会话，请检查服务连接后重试。\n"
        let message = String(repeating: errorLine, count: 10_000 / errorLine.count + 1)
        var dismissals = 0
        let host = NSHostingView(
            rootView: DeletionFailureDetailsView(
                title: "操作未完成", message: message, onDismiss: { dismissals += 1 }
            )
            .environment(\.locale, Locale(identifier: "zh-Hans")))
        // Keep the viewport constrained even if the SwiftUI content asks to grow.
        host.sizingOptions = []
        let size = NSSize(width: 600, height: 500)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        XCTAssertEqual(host.bounds.height, 500, accuracy: 1)
        let views = descendants(in: host)
        // SwiftUI buttons can be rendered without an NSButton subview. Locate
        // the semantic control in the hosting view's Objective-C accessibility tree.
        // SwiftUI's AccessibilityNode responds to NSAccessibility selectors without
        // conforming to NSAccessibilityProtocol, so traverse the selector surface.
        let button = try XCTUnwrap(
            accessibilityDescendants(in: host).first {
                accessibilityString($0, selector: "accessibilityIdentifier") == "deletion-error-dismiss"
            },
            "The long error must leave its dismiss button available")
        let scroll = try XCTUnwrap(
            views.compactMap { $0 as? NSScrollView }.first {
                $0.accessibilityIdentifier() == "deletion-error-scroll-view"
            },
            "Long failure details must use a scrollable body")
        let document = try XCTUnwrap(scroll.documentView)
        let screenFrame = try XCTUnwrap(accessibilityFrame(button))
        let buttonFrame = host.convert(window.convertFromScreen(screenFrame), from: nil)
        let scrollFrame = scroll.convert(scroll.bounds, to: host)

        XCTAssertEqual(accessibilityString(button, selector: "accessibilityRole"), "AXButton")
        XCTAssertEqual(accessibilityString(button, selector: "accessibilityLabel"), "好")
        XCTAssertEqual(accessibilityBool(button, selector: "isAccessibilityEnabled"), true)
        XCTAssertTrue(host.visibleRect.contains(buttonFrame))
        XCTAssertGreaterThan(buttonFrame.width, 0)
        XCTAssertGreaterThan(buttonFrame.height, 0)
        XCTAssertTrue(host.bounds.contains(buttonFrame), "Dismiss button is outside the 500pt host: \(buttonFrame)")
        let bottomInset =
            host.isFlipped
            ? host.bounds.maxY - buttonFrame.maxY : buttonFrame.minY - host.bounds.minY
        XCTAssertGreaterThanOrEqual(bottomInset, 0)
        XCTAssertLessThan(bottomInset, 60, "Dismiss button must stay near the bottom of the window")
        XCTAssertFalse(
            accessibilityDescendants(in: scroll).contains {
                accessibilityString($0, selector: "accessibilityIdentifier") == "deletion-error-dismiss"
            }, "The dismiss button must be outside the scrolling error body")

        XCTAssertTrue(host.bounds.contains(scrollFrame))
        XCTAssertFalse(scrollFrame.intersects(buttonFrame), "The error body must not cover the dismiss button")
        XCTAssertGreaterThan(scroll.contentView.bounds.height, 0)
        XCTAssertGreaterThan(
            document.frame.height, scroll.contentView.bounds.height,
            "The entire long error must overflow the scroll viewport")
        let initialOrigin = scroll.contentView.bounds.origin
        let minimumY = document.frame.minY
        let maximumY = document.frame.maxY - scroll.contentView.bounds.height
        let targetY = abs(initialOrigin.y - minimumY) < 1 ? maximumY : minimumY
        scroll.contentView.scroll(to: NSPoint(x: initialOrigin.x, y: targetY))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 50_000_000)
        host.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(abs(scroll.contentView.bounds.origin.y - initialOrigin.y), 1)
        let finalScreenFrame = try XCTUnwrap(accessibilityFrame(button))
        let finalButtonFrame = host.convert(window.convertFromScreen(finalScreenFrame), from: nil)
        XCTAssertEqual(finalButtonFrame, buttonFrame)
        XCTAssertTrue(host.visibleRect.contains(finalButtonFrame))
        XCTAssertTrue(accessibilityPerformPress(button), "The accessibility press action must reach the SwiftUI button")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(dismissals, 1)
    }

    @MainActor
    private func descendants(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(in: $0) }
    }

    @MainActor
    private func accessibilityDescendants(in root: NSObject) -> [NSObject] {
        var visited = Set<ObjectIdentifier>()
        func visit(_ element: NSObject) -> [NSObject] {
            guard visited.insert(ObjectIdentifier(element)).inserted else { return [] }
            let children = (accessibilityObject(element, selector: "accessibilityChildren") as? [Any]) ?? []
            return [element]
                + children.flatMap { child in
                    (child as? NSObject).map(visit) ?? []
                }
        }
        return visit(root)
    }

    @MainActor
    private func accessibilityObject(_ object: NSObject, selector name: String) -> NSObject? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let getter = unsafeBitCast(object.method(for: selector), to: Getter.self)
        return getter(object, selector)?.takeUnretainedValue() as? NSObject
    }

    @MainActor
    private func accessibilityString(_ object: NSObject, selector name: String) -> String? {
        accessibilityObject(object, selector: name) as? String
    }

    @MainActor
    private func accessibilityBool(_ object: NSObject, selector name: String) -> Bool? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        let getter = unsafeBitCast(object.method(for: selector), to: Getter.self)
        return getter(object, selector)
    }

    @MainActor
    private func accessibilityFrame(_ object: NSObject) -> CGRect? {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> CGRect
        let getter = unsafeBitCast(object.method(for: selector), to: Getter.self)
        return getter(object, selector)
    }

    @MainActor
    private func accessibilityPerformPress(_ object: NSObject) -> Bool {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        guard object.responds(to: selector) else { return false }
        typealias Action = @convention(c) (AnyObject, Selector) -> Bool
        let action = unsafeBitCast(object.method(for: selector), to: Action.self)
        return action(object, selector)
    }
}
