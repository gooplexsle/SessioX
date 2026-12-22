import AppKit
import CodexSessionsCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var store: AppStore
    @State private var isDeletionProgressVisible = false
    @State private var isAttachedThreadDetailsVisible = false

    var body: some View {
        NavigationSplitView {
            ProjectSidebar(store: store)
                .navigationSplitViewColumnWidth(min: 205, ideal: 230, max: 320)
        } content: {
            SessionListView(store: store)
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 440)
        } detail: {
            SessionDetailView(store: store)
                .frame(minWidth: 460)
        }
        .navigationSplitViewStyle(.balanced)
        .tint(Color.accentColor)
        .toolbar {
            if store.isDemo {
                ToolbarItem(placement: .navigation) {
                    Text("演示").font(.caption).foregroundStyle(.secondary)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("刷新会话（⌘R）").disabled(store.isLoading || store.isMutatingSession || isDeletionInteractionBlocked)
                if store.selectedAgentCapabilities.contains(.createSession) {
                    Button(action: store.newSession) { Label("新建会话", systemImage: "square.and.pencil") }
                        .help(
                            L10n.string("在当前项目新建 Codex 会话（⌘N）")
                                .replacingOccurrences(
                                    of: "Codex", with: AgentSwitcher.title(for: store.selectedAgent))
                        )
                        .disabled(
                            store.isLaunching || store.isMutatingSession || isDeletionInteractionBlocked
                                || (store.selectedProject == nil && store.selectedSession == nil))
                }
                AgentSwitcher(store: store, showsCurrentAgent: true)
                    .pickerStyle(.menu)
                    .disabled(isDeletionInteractionBlocked || store.isBatchArchiving)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(.bottom, 24).accessibilityAddTraits(.updatesFrequently)
            }
        }
        .disabled(isDeletionInteractionBlocked)
        .allowsHitTesting(!isDeletionInteractionBlocked)
        .accessibilityHidden(isDeletionInteractionBlocked)
        .overlay {
            if isDeletionInteractionBlocked {
                Color(nsColor: .windowBackgroundColor).opacity(0.6)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { store.isDeletionInteractionLocked },
                set: { _ in }
            ), onDismiss: { isDeletionProgressVisible = false }
        ) {
            DeletionProgressView(store: store)
                .interactiveDismissDisabled()
                .onAppear { isDeletionProgressVisible = true }
        }
        .sheet(
            isPresented: Binding(
                get: { store.isAttachedThreadDetailsPresented },
                set: { if !$0 { store.dismissAttachedThreadDetails() } }
            ),
            onDismiss: {
                isAttachedThreadDetailsVisible = false
                store.attachedThreadDetailsDidDismiss()
            }
        ) {
            AttachedThreadDetailsView(store: store)
                .onAppear { isAttachedThreadDetailsVisible = true }
        }
        .sheet(
            isPresented: Binding(
                get: { isScrollableDeletionErrorPresented },
                set: { if !$0 { store.dismissAlertPresentation() } }
            )
        ) {
            DeletionFailureDetailsView(title: alertTitle, message: store.errorMessage ?? "") {
                store.dismissAlert()
            }
        }
        .alert(
            alertTitle,
            isPresented: Binding(
                get: {
                    !isScrollableDeletionErrorPresented
                        && !isDeletionInteractionBlocked && !isAttachedThreadDetailsVisible
                        && (store.pendingSessionDeletion != nil || store.pendingClaudeForceDeletion != nil
                            || store.errorMessage != nil)
                },
                set: { if !$0 && !isDeletionInteractionBlocked { store.dismissAlertPresentation() } }
            )
        ) {
            if let confirmation = store.pendingClaudeForceDeletion {
                Button("取消", role: .cancel) { store.dismissAlert() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.string("强制移入废纸篓"), role: .destructive) {
                    Task { await store.confirmClaudeForceDeletion(confirmation) }
                }
            } else if let confirmation = store.pendingSessionDeletion {
                Button("取消", role: .cancel) { store.dismissAlert() }
                    .keyboardShortcut(.cancelAction)
                Button(deletionButtonTitle(for: confirmation), role: .destructive) {
                    Task { await store.confirmSessionDeletion(confirmation) }
                }
            } else {
                if let details = store.attachedThreadDeletionDetails {
                    Button("复制阻塞会话 ID") {
                        store.copy(details.blockingThreadIDs.joined(separator: "\n"), message: "已复制阻塞会话 ID")
                    }
                    Button("查看附属会话") { store.presentAttachedThreadDetails(details) }
                }
                if store.sessionDeletionRecovery != nil || store.attachedThreadDeletionDetails != nil {
                    Button(
                        L10n.string(store.sessionDeletionRecovery != nil ? "稍后" : "关闭"),
                        role: .cancel
                    ) { store.dismissAlert() }
                    Button("刷新列表") { Task { await store.refreshAfterSessionDeletion() } }
                        .disabled(store.isLoading || store.isMutatingSession)
                } else {
                    Button("好", role: .cancel) { store.dismissAlert() }
                }
            }
        } message: {
            if let confirmation = store.pendingClaudeForceDeletion {
                Text(claudeForceDeletionConfirmationMessage(confirmation))
            } else if let confirmation = store.pendingSessionDeletion {
                Text(deletionConfirmationMessage(confirmation))
            } else if let details = store.attachedThreadDeletionDetails {
                Text(
                    L10n.string(
                        "%@\n\n阻塞会话 ID：%@\n\n请先单独处理附属会话，再重试原会话。",
                        store.errorMessage ?? details.message,
                        details.blockingThreadIDs.joined(separator: "\n")
                    )
                )
            } else {
                Text(store.errorMessage ?? "")
            }
        }
        .task {
            await store.refresh()
        }
        .onChange(of: store.search) { _, _ in store.reconcileSelection() }
        .onChange(of: store.sort) { _, _ in store.reconcileSelection() }
        .onChange(of: store.selectedSessionID) { _, _ in store.persistSelection() }
    }

    private var isDeletionInteractionBlocked: Bool {
        store.isDeletionInteractionLocked || isDeletionProgressVisible
    }

    private var isScrollableDeletionErrorPresented: Bool {
        guard store.pendingSessionDeletion == nil, store.pendingClaudeForceDeletion == nil,
            store.sessionDeletionRecovery == nil, store.attachedThreadDeletionDetails == nil,
            let errorMessage = store.errorMessage
        else { return false }
        return errorMessage.count > 400
    }

    var alertTitle: String {
        if store.pendingClaudeForceDeletion != nil {
            return L10n.string("将会话及全部关联数据强制移入废纸篓？")
        }
        if let confirmation = store.pendingSessionDeletion {
            if let projectPath = confirmation.missingProjectPath {
                let titleKey =
                    confirmation.missingProjectAgent == .claudeCode
                    ? "将“%@”的 %ld 个关联会话移入废纸篓？"
                    : "永久删除“%@”的 %ld 个关联会话？"
                return L10n.string(
                    titleKey, URL(fileURLWithPath: projectPath).lastPathComponent, confirmation.sessions.count)
            }
            if confirmation.isAttachedThread { return L10n.string("永久删除此附属会话？") }
            if store.selectedAgent == .claudeCode {
                return confirmation.sessions.count > 1
                    ? L10n.string("将 %ld 个 Claude Code 会话移入废纸篓？", confirmation.sessions.count)
                    : L10n.string("将此 Claude Code 会话移入废纸篓？")
            }
            if store.selectedAgent == .openCode {
                return confirmation.sessions.count > 1
                    ? L10n.string("永久删除 %ld 个 OpenCode 会话？", confirmation.sessions.count)
                    : L10n.string("永久删除此 OpenCode 会话？")
            }
            return confirmation.sessions.count > 1
                ? L10n.string("永久删除 %ld 个会话？", confirmation.sessions.count)
                : L10n.string("永久删除会话？")
        }
        return store.sessionDeletionRecovery?.title
            ?? (store.attachedThreadDeletionDetails == nil
                ? L10n.string("操作未完成") : L10n.string("附属会话阻止了删除"))
    }

    func claudeForceDeletionConfirmationMessage(_ confirmation: SessionDeletionRequest) -> String {
        let titles = confirmation.sessions.prefix(3).map { "• \(confirmationTitle($0, limit: 80))" }
            .joined(separator: "\n")
        let remaining =
            confirmation.sessions.count > 3
            ? "\n\(L10n.string("另有 %ld 个选中会话。", confirmation.sessions.count - 3))" : ""
        return """
            \(L10n.string("已选中 %ld 个会话：", confirmation.sessions.count))
            \(titles)\(remaining)

            \(L10n.string("普通删除发现未识别的关联内容，尚未移动这些会话的数据。继续将把所列 Claude Code 会话的主 JSONL 文件和整个关联目录（包括未识别的文件及子目录）移入 macOS 废纸篓。项目文件夹不会被删除。你可以稍后在 Finder 废纸篓中恢复这些数据。"))
            """
    }

    func deletionConfirmationMessage(_ confirmation: SessionDeletionRequest) -> String {
        if let projectPath = confirmation.missingProjectPath,
            let agent = confirmation.missingProjectAgent
        {
            return missingProjectDeletionConfirmationMessage(confirmation, projectPath: projectPath, agent: agent)
        }
        if !confirmation.isAttachedThread, store.selectedAgent == .claudeCode {
            return claudeCodeDeletionConfirmationMessage(confirmation)
        }

        let sessions = confirmation.sessions
        guard let session = sessions.first else { return "" }
        if sessions.count > 1 {
            let titles = sessions.prefix(3).map { "• \(confirmationTitle($0, limit: 60))" }.joined(separator: "\n")
            let remaining: String
            if sessions.count > 3 {
                remaining = "\n\(L10n.string("另有 %ld 个选中会话。", sessions.count - 3))"
            } else {
                remaining = ""
            }
            let projectDescription: String
            let projectPaths = Set(sessions.map(\.projectPath))
            if let projectPath = projectPaths.first, projectPaths.count == 1 {
                projectDescription = L10n.string("项目：%@", projectPath)
            } else if store.selectedAgent == .openCode {
                projectDescription = L10n.string("范围：多个项目")
            } else {
                projectDescription = L10n.string("范围：已归档会话（多个项目）")
            }
            return """
                \(projectDescription)
                \(L10n.string("已选中 %ld 个会话：", sessions.count))
                \(titles)\(remaining)

                \(store.selectedAgent == .openCode
                    ? L10n.string("将通过 OpenCode 永久删除这些选中会话及其子会话的历史记录，此操作无法撤销。项目文件不会被删除。")
                    : L10n.string("将永久删除这些选中会话及其派生子会话的历史记录，此操作无法撤销。项目文件不会被删除。"))
                """
        }
        let attachedMessage: String
        if confirmation.isAttachedThread {
            attachedMessage = "\n\n\(L10n.string("原会话需要另行确认删除；如仍有其他附属会话，Codex 会继续提示。"))"
        } else {
            attachedMessage = ""
        }
        return """
            \(L10n.string("会话：%@", confirmationTitle(session, limit: 100)))
            \(L10n.string("项目：%@", session.projectPath))
            \(L10n.string("会话 ID：%@", session.id))

            \(store.selectedAgent == .openCode
                ? L10n.string("将通过 OpenCode 永久删除此会话及其子会话的历史记录，此操作无法撤销。项目文件不会被删除。")
                : L10n.string("将永久删除此会话及其派生子会话的历史记录，此操作无法撤销。项目文件不会被删除。"))\(attachedMessage)
            """
    }

    private func claudeCodeDeletionConfirmationMessage(_ confirmation: SessionDeletionRequest) -> String {
        let sessions = confirmation.sessions
        guard let session = sessions.first else { return "" }

        if sessions.count > 1 {
            let titles = sessions.prefix(3).map { "• \(confirmationTitle($0, limit: 60))" }.joined(separator: "\n")
            let remaining =
                sessions.count > 3
                ? "\n\(L10n.string("另有 %ld 个选中会话。", sessions.count - 3))" : ""
            let projectPaths = Set(sessions.map(\.projectPath))
            let projectDescription: String
            if let projectPath = projectPaths.first, projectPaths.count == 1 {
                projectDescription = L10n.string("项目：%@", projectPath)
            } else {
                projectDescription = L10n.string("范围：已归档会话（多个项目）")
            }

            return """
                \(projectDescription)
                \(L10n.string("已选中 %ld 个会话：", sessions.count))
                \(titles)\(remaining)

                \(L10n.string("将把选中的 Claude Code 本地会话 JSONL 文件以及（如有）已识别的子代理记录移入 macOS 废纸篓。你可以稍后在 Finder 中恢复这些文件。"))
                """
        }

        return """
            \(L10n.string("会话：%@", confirmationTitle(session, limit: 100)))
            \(L10n.string("项目：%@", session.projectPath))
            \(L10n.string("会话 ID：%@", session.id))

            \(L10n.string("将把此 Claude Code 本地会话 JSONL 文件以及（如有）已识别的子代理记录移入 macOS 废纸篓。你可以稍后在 Finder 中恢复这些文件。"))
            """
    }

    private func deletionButtonTitle(for confirmation: SessionDeletionRequest) -> String {
        if confirmation.missingProjectPath != nil {
            switch confirmation.missingProjectAgent {
            case .some(.claudeCode):
                return L10n.string("将此项目的 %ld 个会话移入废纸篓", confirmation.sessions.count)
            case .some(.codex), .some(.openCode), .none:
                return L10n.string("永久删除此项目的 %ld 个关联会话", confirmation.sessions.count)
            }
        }
        if confirmation.isAttachedThread { return L10n.string("永久删除附属会话") }
        if store.selectedAgent == .claudeCode {
            return confirmation.sessions.count > 1
                ? L10n.string("移入废纸篓 %ld 个会话", confirmation.sessions.count)
                : L10n.string("移入废纸篓")
        }
        return confirmation.sessions.count > 1
            ? L10n.string("永久删除 %ld 个会话", confirmation.sessions.count)
            : L10n.string("永久删除")
    }

    private func missingProjectDeletionConfirmationMessage(
        _ confirmation: SessionDeletionRequest, projectPath: String, agent: AgentID
    ) -> String {
        let titles = confirmation.sessions.prefix(3)
            .map { "• \(confirmationTitle($0, limit: 60))" }
            .joined(separator: "\n")
        let remaining =
            confirmation.sessions.count > 3
            ? "\n\(L10n.string("另有 %ld 个会话未列出。", confirmation.sessions.count - 3))" : ""
        let headingKey: String
        let consequenceKey: String
        switch agent {
        case .claudeCode:
            headingKey = "此项目目录已不存在。SessioX 仍记录 %ld 个 Claude Code 会话："
            consequenceKey =
                "确认后，SessioX 将把这 %ld 个 Claude Code 会话的主 JSONL 文件及其整个关联目录（包括未识别文件和子目录）移入 macOS 废纸篓。可稍后在 Finder 废纸篓恢复数据；项目目录已不存在，不会删除项目文件夹。"
        case .codex:
            headingKey = "此项目目录已不存在。SessioX 仍记录 %ld 个 Codex 会话："
            consequenceKey =
                "确认后，SessioX 将通过 Codex 会话接口永久删除这 %ld 个会话及其派生子会话历史。此操作不移入 macOS 废纸篓，不能从废纸篓恢复；项目目录已不存在，不会删除项目文件夹。"
        case .openCode:
            headingKey = "此项目目录已不存在。SessioX 仍记录 %ld 个 OpenCode 会话："
            consequenceKey =
                "确认后，SessioX 将永久删除这 %ld 个 OpenCode 会话及其子会话历史：仅存在于旧版记录中的会话由 SessioX 在本地清理，其余会话通过 OpenCode CLI 删除。数据不会移入 macOS 废纸篓，无法从废纸篓恢复；不会删除项目文件夹。"
        }
        return """
            \(L10n.string("项目文件夹：%@", projectPath))
            \(L10n.string(headingKey, confirmation.sessions.count))
            \(titles)\(remaining)

            \(L10n.string(consequenceKey, confirmation.sessions.count))
            """
    }

    private func confirmationTitle(_ session: ThreadMetadata, limit: Int) -> String {
        let title = session.displayTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.count > limit ? String(title.prefix(limit)) + "…" : title
    }
}

struct DeletionFailureDetailsView: View {
    let title: String
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.vertical) {
                Text(message)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("deletion-error-scroll-view")

            HStack {
                Spacer()
                Button("好", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("deletion-error-dismiss")
            }
        }
        .padding(18)
        .frame(width: 560, height: 460)
    }
}
