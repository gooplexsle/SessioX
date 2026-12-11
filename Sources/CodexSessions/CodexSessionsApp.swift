import AppKit
import CodexSessionsCore
import Combine
import SwiftUI

@main
struct CodexSessionsApp: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var delegate
    @StateObject private var store = AppStore(
        diagnosticLog: ProcessInfo.processInfo.arguments.contains("--demo") ? nil : .shared)

    var body: some Scene {
        Window("SessioX", id: "main") {
            ContentView(store: store)
                .environment(\.locale, store.language.locale)
                .onAppear { delegate.store = store }
                .frame(minWidth: 1040, minHeight: 680)
        }
        .defaultSize(width: 1400, height: 900)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                SettingsLink { Text(L10n.string("设置…")) }
                    .keyboardShortcut(",")
                    .disabled(store.isDeletionInteractionLocked)
            }
            CommandGroup(replacing: .newItem) {
                if store.selectedAgentCapabilities.contains(.createSession) {
                    Button(L10n.string("新建 Codex 会话"), action: store.newSession).keyboardShortcut("n")
                        .disabled(
                            store.isLaunching || store.isMutatingSession
                                || (store.selectedProject == nil && store.selectedSession == nil))
                }
            }
            CommandGroup(after: .toolbar) {
                Picker(L10n.string("外观"), selection: Binding(get: { store.appearance }, set: store.setAppearance)) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .disabled(store.isDeletionInteractionLocked)
            }
            CommandMenu(L10n.string("Agent")) {
                AgentSwitcher(store: store)
                    .disabled(store.isDeletionInteractionLocked || store.isBatchArchiving)
            }
            CommandGroup(replacing: .help) {
                Button(L10n.string("导出诊断日志…"), systemImage: "doc.text.magnifyingglass", action: store.exportDiagnostics)
                    .disabled(!store.canExportDiagnostics)
            }
            CommandMenu(L10n.string("会话")) {
                Button(L10n.string("继续选中会话")) { if let session = store.selectedSession { store.resume(session) } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(store.selectedSession == nil || store.isLaunching || store.isMutatingSession)
                Button(L10n.string("在终端打开项目目录")) {
                    if let path = store.selectedProject ?? store.selectedSession?.projectPath {
                        store.openTerminal(path)
                    }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(
                    store.isDeletionInteractionLocked || (store.selectedProject == nil && store.selectedSession == nil))
                Divider()
                Button(L10n.string("搜索会话")) {
                    guard !store.isDeletionInteractionLocked else { return }
                    NotificationCenter.default.post(name: .focusSessionSearch, object: nil)
                }
                .keyboardShortcut("f")
                .disabled(store.isDeletionInteractionLocked)
                Button(L10n.string("刷新会话")) { Task { await store.refresh() } }.keyboardShortcut("r")
                    .disabled(store.isLoading || store.isMutatingSession)
                Button(L10n.string("收藏 / 取消收藏")) {
                    if let session = store.selectedSession { store.toggleFavorite(session) }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(store.isDeletionInteractionLocked || store.selectedSession == nil)
                Button(L10n.string("导出当前对话…"), action: store.exportTranscript)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(store.isDeletionInteractionLocked || store.transcript.messages.isEmpty)
                Divider()
                if store.selectedAgentCapabilities.contains(.archive) {
                    Button(L10n.string(store.selectedSession?.isArchived == true ? "取消归档选中会话" : "归档选中会话")) {
                        if let session = store.selectedSession {
                            Task { await store.setSessionArchived(session, archived: !session.isArchived) }
                        }
                    }
                    .disabled(store.selectedSession == nil || !store.canArchiveSession)
                }
                if store.selectedAgentCapabilities.contains(.delete) {
                    Button(
                        store.isBatchSelecting
                            ? L10n.string("删除勾选的 %ld 个会话…", store.batchSelectedSessionIDs.count)
                            : L10n.string("删除选中会话…"),
                        role: .destructive
                    ) {
                        if store.isBatchSelecting {
                            store.requestBatchSessionDeletion()
                        } else if let session = store.selectedSession {
                            store.requestSessionDeletion(session)
                        }
                    }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(
                        !store.canDeleteSession
                            || (store.isBatchSelecting
                                ? store.batchSelectedSessionIDs.isEmpty : store.selectedSession == nil)
                    )
                }
            }
        }
        Settings {
            SettingsView(store: store)
                .environment(\.locale, store.language.locale)
        }
    }

}

extension Notification.Name {
    static let focusSessionSearch = Notification.Name("focusSessionSearch")
}

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore? {
        didSet {
            if didFinishLaunching { observeAppearance() }
        }
    }
    private var didFinishLaunching = false
    private var appearanceSubscription: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        observeAppearance()
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            let icon = NSImage(contentsOf: iconURL), icon.isValid
        {
            NSApp.applicationIconImage = icon
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if ProcessInfo.processInfo.arguments.contains("--compact") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSApp.windows.first?.setContentSize(NSSize(width: 1080, height: 740))
                NSApp.windows.first?.center()
            }
        }
    }

    private func observeAppearance() {
        appearanceSubscription = store?.$preferences
            .map { AppAppearance(rawValue: $0.appearance) ?? .system }
            .removeDuplicates()
            .sink { appearance in NSApp.appearance = appearance.nativeAppearance }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        guard !store.isDeletionInteractionLocked else { return .terminateCancel }
        Task {
            await store.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
