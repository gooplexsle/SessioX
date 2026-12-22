import AppKit
import CodexSessionsCore
import SwiftUI
import Vision
import XCTest

@testable import CodexSessions

final class ProjectSidebarRenderingTests: XCTestCase {
    @MainActor
    func testGitBranchAndDetachedHeadRenderWithPathsWithoutAddingANonGitSubtitle() async throws {
        let fixture = try SidebarRenderingFixture()
        defer { fixture.remove() }
        let paths = fixture.paths
        let branch = "feature/sidebar-project-search"
        let reader = SidebarRenderingBranchReader([
            paths[0]: .branch(branch), paths[1]: .detached("abc1234"),
        ])
        let rendered = SidebarRenderingWindow(store: fixture.store, reader: reader, width: 320, dark: false)
        defer { rendered.window.close() }
        try await rendered.waitForBranches(reader, count: paths.count)

        let text = try rendered.recognizedText()
        XCTAssertTrue(text.contains { $0.string.contains("feature/sidebar") })
        XCTAssertTrue(text.contains { $0.string.contains("abc1234") })
        XCTAssertGreaterThanOrEqual(text.filter { $0.string.contains("/tmp/rendering") }.count, paths.count)
    }

    @MainActor
    func testBranchRowsKeepProjectControlsVisibleAcrossSidebarWidthsAndAppearances() async throws {
        let fixture = try SidebarRenderingFixture()
        defer { fixture.remove() }
        let branch = "feature/very-long-sidebar-branch-name-for-truncation-check"

        for dark in [false, true] {
            for width: CGFloat in [205, 320] {
                let reader = SidebarRenderingBranchReader([
                    fixture.paths[0]: .branch(branch), fixture.paths[1]: .detached("abc1234"),
                ])
                let rendered = SidebarRenderingWindow(
                    store: fixture.store, reader: reader, width: width, dark: dark)
                try await rendered.waitForBranches(reader, count: fixture.paths.count)
                defer { rendered.window.close() }

                let removalButtons = rendered.descendants.compactMap { $0 as? NSButton }
                XCTAssertEqual(removalButtons.count, fixture.paths.count)
                for button in removalButtons {
                    let frame = button.convert(button.bounds, to: rendered.host)
                    XCTAssertGreaterThan(frame.width, 8)
                    XCTAssertGreaterThanOrEqual(width - frame.maxX, 8)
                    XCTAssertLessThanOrEqual(width - frame.maxX, 30)
                    XCTAssertTrue(button.isEnabled)
                }

                let text = try rendered.recognizedText()
                XCTAssertTrue(text.contains { $0.string.contains("truncation-check") || $0.string.contains("n-check") })
                if width >= 320 {
                    XCTAssertTrue(text.contains { $0.string.contains("abc1234") })
                }
                XCTAssertGreaterThanOrEqual(
                    text.filter { $0.string.contains("/tmp/ren") }.count,
                    fixture.paths.count)
                XCTAssertTrue(text.contains { $0.string.contains("Plain Project") })
                XCTAssertFalse(text.contains { $0.string.contains("Git branch") })

                for button in removalButtons {
                    let buttonFrame = button.convert(button.bounds, to: rendered.host)
                    let countRect = CGRect(
                        x: buttonFrame.minX - 32, y: buttonFrame.minY - 2, width: 27, height: 21)
                    let bitmap = try XCTUnwrap(
                        rendered.host.bitmapImageRepForCachingDisplay(in: rendered.host.bounds))
                    rendered.host.cacheDisplay(in: rendered.host.bounds, to: bitmap)
                    let image = try XCTUnwrap(bitmap.cgImage)
                    let scale = CGFloat(image.width) / rendered.host.bounds.width
                    let countImage = try XCTUnwrap(
                        image.cropping(to: countRect.applying(.init(scaleX: scale, y: scale))))
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.recognitionLanguages = ["en-US"]
                    request.usesLanguageCorrection = false
                    try VNImageRequestHandler(cgImage: countImage).perform([request])
                    let counts = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    XCTAssertEqual(counts, ["123"], "The exact project session count must stay visible")
                }
            }
        }
    }

    @MainActor
    func testProjectSearchFiltersProductionRowsAndCanBeCleared() async throws {
        let fixture = try SidebarRenderingFixture()
        defer { fixture.remove() }
        let reader = SidebarRenderingBranchReader([:])
        let rendered = SidebarRenderingWindow(store: fixture.store, reader: reader, width: 320, dark: false)
        defer { rendered.window.close() }
        try await rendered.waitForBranches(reader, count: fixture.paths.count)

        let searchField = try XCTUnwrap(rendered.searchField)
        rendered.enterText("detached")
        try await rendered.waitForLayout()
        var text = try rendered.recognizedText()
        XCTAssertTrue(text.contains { $0.string.contains("Detached Project") })
        XCTAssertFalse(text.contains { $0.string.contains("Branch Project") })
        XCTAssertEqual(searchField.stringValue, "detached")

        rendered.enterText("no-project-matches-this-query")
        try await rendered.waitForLayout()
        text = try rendered.recognizedText()
        XCTAssertTrue(text.contains { $0.string.contains("没有匹配的项目") })

        let clearButton = try XCTUnwrap(rendered.searchClearButton(near: searchField))
        clearButton.performClick(nil)
        try await rendered.waitForLayout()
        text = try rendered.recognizedText()
        XCTAssertTrue(text.contains { $0.string.contains("Branch Project") })
        XCTAssertEqual(searchField.stringValue, "")
    }

    @MainActor
    func testMissingProjectDirectoryIsMarkedForNonDemoProjectsOnly() async throws {
        let fixture = try SidebarRenderingFixture(demo: false, includeExistingProject: true)
        defer { fixture.remove() }
        let reader = SidebarRenderingBranchReader([:])
        let rendered = SidebarRenderingWindow(store: fixture.store, reader: reader, width: 320, dark: false)
        defer { rendered.window.close() }
        try await rendered.waitForBranches(reader, count: fixture.paths.count)

        let text = try rendered.recognizedText()
        XCTAssertTrue(text.contains { $0.string.contains("Missing Project") })
        XCTAssertTrue(text.contains { $0.string == "缺失" })
        XCTAssertTrue(text.contains { $0.string.contains("Existing Project") })
        XCTAssertEqual(text.filter { $0.string == "缺失" }.count, 1)
        let missingIndex = try XCTUnwrap(text.firstIndex { $0.string.contains("Missing Project") })
        let existingIndex = try XCTUnwrap(text.firstIndex { $0.string.contains("Existing Project") })
        XCTAssertLessThan(missingIndex, existingIndex)
    }
}

@MainActor
private struct SidebarRenderingFixture {
    let directory: URL
    let store: AppStore
    let previousLanguage: AppLanguage
    let paths: [String]

    init(demo: Bool = true, includeExistingProject: Bool = false) throws {
        previousLanguage = L10n.language
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SidebarRenderingTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if includeExistingProject {
            let existingPath = directory.appendingPathComponent("Existing Project")
            try FileManager.default.createDirectory(at: existingPath, withIntermediateDirectories: true)
            paths = [existingPath.path, directory.appendingPathComponent("Missing Project").path]
        } else {
            paths = [
                "/tmp/rendering-projects/Branch Project",
                "/tmp/rendering-projects/Detached Project",
                "/tmp/rendering-projects/Plain Project",
            ]
        }
        store = AppStore(
            preferencesURL: directory.appendingPathComponent("preferences.json"), demo: demo,
            agentProviderRegistry: try AgentProviderRegistry(providers: []))
        L10n.setLanguage(.english)
        store.sessions = paths.enumerated().flatMap { projectIndex, path in
            (0..<123).map { sessionIndex in
                SessionRecord(
                    id: "sidebar-render-\(projectIndex)-\(sessionIndex)", projectPath: path,
                    title: "Synthetic session", preview: "", createdAt: Date(timeIntervalSince1970: 1),
                    updatedAt: Date(timeIntervalSince1970: Double(projectIndex + 1)), isArchived: false)
            }
        }
    }

    func remove() {
        L10n.setLanguage(previousLanguage)
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor SidebarRenderingBranchReader: ProjectGitBranchReading {
    private let results: [String: ProjectGitBranch]
    private var requestedPaths: Set<String> = []

    init(_ results: [String: ProjectGitBranch]) {
        self.results = results
    }

    func branch(for projectPath: String, forceRefresh: Bool) async -> ProjectGitBranch? {
        requestedPaths.insert(projectPath)
        return results[projectPath]
    }

    func requestCount() -> Int { requestedPaths.count }
}

@MainActor
private final class SidebarRenderingWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(store: AppStore, reader: any ProjectGitBranchReading, width: CGFloat, dark: Bool) {
        host = NSHostingView(
            rootView: AnyView(
                ProjectSidebar(store: store, branchReader: reader)
                    .environment(\.scenePhase, .active)
                    .environment(\.colorScheme, dark ? .dark : .light)))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 640),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
    }

    func waitForBranches(_ reader: SidebarRenderingBranchReader, count: Int) async throws {
        let deadline = Date().addingTimeInterval(3)
        while await reader.requestCount() < count, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let requestCount = await reader.requestCount()
        XCTAssertEqual(requestCount, count)
        try await Task.sleep(nanoseconds: 200_000_000)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    func recognizedText() throws -> [VNRecognizedText] {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try XCTUnwrap(bitmap.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first }
    }

    var descendants: [NSView] {
        func descendants(in view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants(in: $0) }
        }
        return descendants(in: host)
    }

    var searchField: NSTextField? {
        descendants.compactMap { $0 as? NSTextField }.first {
            String(describing: type(of: $0)).contains("AppKitTextField")
        }
    }

    func searchClearButton(near searchField: NSTextField) -> NSButton? {
        let searchFrame = searchField.convert(searchField.bounds, to: host)
        return descendants.compactMap { $0 as? NSButton }.min {
            let first = $0.convert($0.bounds, to: host)
            let second = $1.convert($1.bounds, to: host)
            return abs(first.midY - searchFrame.midY) < abs(second.midY - searchFrame.midY)
        }
    }

    func enterText(_ text: String) {
        guard let searchField else {
            XCTFail("The project search field must be present in the rendered sidebar")
            return
        }
        window.makeFirstResponder(searchField)
        searchField.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: searchField)
        _ = searchField.sendAction(searchField.action, to: searchField.target)
        searchField.validateEditing()
    }

    func waitForLayout() async throws {
        try await Task.sleep(nanoseconds: 150_000_000)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
}
