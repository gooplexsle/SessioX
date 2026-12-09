import AppKit
import CodexSessionsCore
import SwiftUI
import Vision
import XCTest

@testable import CodexSessions

final class ProjectSidebarTests: XCTestCase {
    @MainActor
    func testProjectNamesRemainVisibleAcrossSidebarWidthsAndAppearances() async throws {
        let application = NSApplication.shared
        let originalAppearance = application.appearance
        defer { application.appearance = originalAppearance }
        let fixture = try MutationFixture()
        defer { fixture.remove() }
        let log = DiagnosticLog(directoryURL: fixture.directory.appendingPathComponent("diagnostics"))
        let store = AppStore(preferencesURL: fixture.preferencesURL, demo: false, diagnosticLog: log)
        let paths = [
            "/tmp/synthetic sidebar/中文项目文件夹非常长的项目名称",
            "/tmp/synthetic sidebar/Project Alpha with a long folder name",
            "/tmp/synthetic sidebar/Archived Project with spaces",
        ]
        store.sessions = paths.enumerated().flatMap { index, path in
            (0..<123).map { sessionIndex in
                SessionRecord(
                    id: "sidebar-\(index)-\(sessionIndex)", projectPath: path, title: "Synthetic session", preview: "",
                    createdAt: Date(timeIntervalSince1970: 1),
                    updatedAt: Date(timeIntervalSince1970: Double(index + 1)), isArchived: index == 2)
            }
        }
        store.navigation = .project(paths[1])

        for dark in [false, true] {
            application.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for width: CGFloat in [205, 230, 320] {
                let host = NSHostingView(rootView: ProjectSidebar(store: store))
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: width, height: 620),
                    styleMask: [.titled, .closable], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                window.makeKeyAndOrderFront(nil)
                defer { window.close() }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 200_000_000)
                let removalButtons = descendants(in: host).compactMap { $0 as? NSButton }
                XCTAssertEqual(removalButtons.count, paths.count)
                for button in removalButtons {
                    let frame = button.convert(button.bounds, to: host)
                    XCTAssertGreaterThan(frame.width, 8)
                    XCTAssertGreaterThanOrEqual(width - frame.maxX, 8)
                    XCTAssertLessThanOrEqual(width - frame.maxX, 30)
                    XCTAssertTrue(button.isEnabled)
                }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = try XCTUnwrap(bitmap.cgImage)
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                try VNImageRequestHandler(cgImage: image).perform([request])
                let visible = (request.results ?? []).compactMap { $0.topCandidates(1).first }
                for name in ["中文", "Project", "Archived"] {
                    let text = try XCTUnwrap(visible.first { $0.string.contains(name) })
                    let range = try XCTUnwrap(text.string.range(of: name))
                    let frame = try XCTUnwrap(try text.boundingBox(for: range)?.boundingBox)
                    XCTAssertGreaterThan(frame.width * width, 20)
                }
                XCTAssertGreaterThanOrEqual(visible.filter { $0.string.contains("/tmp") }.count, paths.count)
                for button in removalButtons {
                    let buttonFrame = button.convert(button.bounds, to: host)
                    let countRect = CGRect(x: buttonFrame.minX - 32, y: buttonFrame.minY - 2, width: 27, height: 21)
                    let scale = CGFloat(image.width) / host.bounds.width
                    let countImage = try XCTUnwrap(
                        image.cropping(to: countRect.applying(.init(scaleX: scale, y: scale))))
                    let countRequest = VNRecognizeTextRequest()
                    countRequest.recognitionLevel = .accurate
                    countRequest.recognitionLanguages = ["en-US"]
                    countRequest.usesLanguageCorrection = false
                    try VNImageRequestHandler(cgImage: countImage).perform([countRequest])
                    let counts = (countRequest.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                    XCTAssertEqual(counts, ["123"], "The exact count must render beside each project")
                }
                if ProcessInfo.processInfo.environment["SESSIOX_SIDEBAR_CAPTURE"] == "1" {
                    try bitmap.representation(using: .png, properties: [:])?.write(
                        to: URL(
                            fileURLWithPath: "/tmp/SessioX-full-sidebar-\(Int(width))-\(dark ? "dark" : "light").png"))
                }
                if width == 205 {
                    let removalButton = try XCTUnwrap(removalButtons.first)
                    removalButton.performClick(nil)
                    try await Task.sleep(nanoseconds: 150_000_000)
                    let confirmation = try XCTUnwrap(window.attachedSheet)
                    let cancel = try XCTUnwrap(
                        descendants(in: try XCTUnwrap(confirmation.contentView)).compactMap { $0 as? NSButton }
                            .first { $0.title == "取消" })
                    cancel.performClick(nil)
                    try await Task.sleep(nanoseconds: 150_000_000)
                    XCTAssertEqual(store.projects.count, paths.count)
                }
            }
        }
        let snapshotURL = fixture.directory.appendingPathComponent("snapshot.jsonl")
        try await log.exportSnapshot(to: snapshotURL)
        let snapshot = try String(contentsOf: snapshotURL, encoding: .utf8)
        let layoutEvents = try snapshot.split(separator: "\n").compactMap { line -> [String: String]? in
            let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            guard event?["event"] as? String == "sidebar.project_layout" else { return nil }
            return event?["fields"] as? [String: String]
        }
        XCTAssertEqual(Set(layoutEvents.compactMap { $0["project_token"] }).count, paths.count)
        for width in [205, 230, 320] {
            for scheme in ["light", "dark"] {
                let matching = layoutEvents.filter {
                    $0["color_scheme"] == scheme && abs((Double($0["row_width"] ?? "") ?? 0) - Double(width - 32)) < 8
                }
                XCTAssertEqual(Set(matching.compactMap { $0["project_token"] }).count, paths.count)
                XCTAssertTrue(matching.allSatisfy { (Double($0["text_width"] ?? "") ?? 0) > 40 })
                XCTAssertTrue(matching.allSatisfy { (Double($0["text_height"] ?? "") ?? 0) > 20 })
            }
        }
        for path in paths {
            XCTAssertFalse(snapshot.contains(path))
            XCTAssertFalse(snapshot.contains(URL(fileURLWithPath: path).lastPathComponent))
        }
    }

    @MainActor
    func testProjectNamesRemainVisibleInsideProductionNavigationSplitView() async throws {
        for width: CGFloat in [1040, 1200] {
            try await verifyProductionNavigationSplitView(width: width)
        }
    }

    @MainActor
    private func verifyProductionNavigationSplitView(width: CGFloat) async throws {
        let fixture = try MutationFixture()
        defer { fixture.remove() }

        let records = [
            mutationSession("sidebar-alpha", project: "Project Alpha"),
            mutationSession("sidebar-beta", project: "Project Beta"),
            mutationSession("sidebar-archived", project: "Archived Gamma", archived: true),
        ]
        let client = MutationClient([
            .success("thread/list", mutationThreads(Array(records.prefix(2)))),
            .success("thread/list", mutationThreads(Array(records.suffix(1)))),
            .success("thread/items/list", .object(["data": .array([]), "nextCursor": .null])),
        ])
        let log = DiagnosticLog(directoryURL: fixture.directory.appendingPathComponent("diagnostics"))
        let store = AppStore(
            repository: SessionRepository(client: client), preferencesURL: fixture.preferencesURL,
            demo: false, diagnosticLog: log)
        let host = NSHostingView(
            rootView: ContentView(store: store).frame(minWidth: 1040, minHeight: 680))
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: width, height: 680),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        host.layoutSubtreeIfNeeded()
        let refreshDeadline = Date().addingTimeInterval(4)
        while (store.isLoading || store.lastRefreshed == nil) && Date() < refreshDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(store.isLoading)
        XCTAssertNotNil(store.lastRefreshed)
        XCTAssertEqual(store.sessions.count, records.count)
        XCTAssertEqual(store.projects.count, records.count)
        XCTAssertGreaterThanOrEqual(host.bounds.width, 1040)
        let transcriptDeadline = Date().addingTimeInterval(3)
        var calls = await client.calls()
        while calls.count < 3 && Date() < transcriptDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            calls = await client.calls()
        }
        let transcriptCompletionDeadline = Date().addingTimeInterval(3)
        while store.isLoadingTranscript && Date() < transcriptCompletionDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(store.isLoadingTranscript)
        XCTAssertEqual(calls.map(\.method), ["thread/list", "thread/list", "thread/items/list"])
        XCTAssertEqual(
            calls.filter { $0.method == "thread/list" }.map { $0.params["archived"].bool }, [false, true])

        let snapshotURL = fixture.directory.appendingPathComponent("sidebar-layout.jsonl")
        var latestLayoutByProject: [String: [String: String]] = [:]
        let layoutDeadline = Date().addingTimeInterval(3)
        while Date() < layoutDeadline {
            try await log.exportSnapshot(to: snapshotURL)
            let snapshot = try String(contentsOf: snapshotURL, encoding: .utf8)
            let events = try snapshot.split(separator: "\n").compactMap { line -> [String: String]? in
                let entry = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                guard entry?["event"] as? String == "sidebar.project_layout",
                    let fields = entry?["fields"] as? [String: String]
                else { return nil }
                return fields
            }
            for fields in events {
                if let token = fields["project_token"] { latestLayoutByProject[token] = fields }
            }
            if latestLayoutByProject.count == records.count,
                latestLayoutByProject.values.allSatisfy({
                    (Double($0["row_width"] ?? "") ?? 0) > 89
                        && (Double($0["text_width"] ?? "") ?? 0) > 40
                        && (Double($0["text_height"] ?? "") ?? 0) > 20
                })
            {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(latestLayoutByProject.count, records.count)
        XCTAssertTrue(latestLayoutByProject.values.allSatisfy { (Double($0["row_width"] ?? "") ?? 0) > 89 })
        XCTAssertTrue(latestLayoutByProject.values.allSatisfy { (Double($0["text_width"] ?? "") ?? 0) > 40 })
        XCTAssertTrue(latestLayoutByProject.values.allSatisfy { (Double($0["text_height"] ?? "") ?? 0) > 20 })

        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let screenshotURL = URL(fileURLWithPath: "/tmp/SessioX-parent-sidebar-\(Int(width)).png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: screenshotURL)
        await store.shutdown()
    }

    @MainActor
    private func descendants(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(in: $0) }
    }
}
