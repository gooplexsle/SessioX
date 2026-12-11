import CodexSessionsCore
import SwiftUI

private struct AssistantAgentNameKey: EnvironmentKey {
    static let defaultValue = L10n.string("Codex")
}

private extension EnvironmentValues {
    var assistantAgentName: String {
        get { self[AssistantAgentNameKey.self] }
        set { self[AssistantAgentNameKey.self] = newValue }
    }
}

struct SessionDetailView: View {
    @ObservedObject var store: AppStore
    @State private var showingInfo = false

    var body: some View {
        Group {
            if let session = store.selectedSession {
                VStack(spacing: 0) {
                    header(session)
                    Divider()
                    conversation
                    Divider()
                    HStack(spacing: 8) {
                        Image(systemName: "text.bubble").foregroundStyle(.secondary)
                        Text(L10n.string("%ld 条已加载消息", store.transcript.messages.count))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(L10n.string("在 %@ 中继续 · ⌘↩", store.preferences.terminal.name))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 24).padding(.vertical, 12)
                }
            } else {
                ContentUnavailableView {
                    Label("选择一段会话", systemImage: "text.bubble")
                } description: {
                    Text(emptySelectionDescription)
                } actions: {
                    Button("刷新会话") { Task { await store.refresh() } }
                        .buttonStyle(.borderedProminent).disabled(store.isLoading || store.isMutatingSession)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(
            id:
                "\(store.selectedAgent.rawValue)-\(store.selectedSessionID ?? "")-\(store.refreshRevision)-\(store.includeTools)"
        ) {
            await store.loadTranscript()
        }
    }

    private var emptySelectionDescription: String {
        if store.selectedAgent == .codex {
            return L10n.string(
                "从左侧选择项目和会话查看对话。\n如果还没有会话，请先在终端使用 Codex，再刷新列表。")
        }
        return L10n.string(
            "从左侧选择项目和会话查看对话。\n如果还没有会话，请先在终端使用 Codex，再刷新列表。"
        ).replacingOccurrences(of: "Codex", with: AgentSwitcher.title(for: store.selectedAgent))
    }

    private func header(_ session: SessionRecord) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(Color.accentColor)
                Text(session.projectName).fontWeight(.medium).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                Text("会话").foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.toggleFavorite(session)
                } label: {
                    Image(
                        systemName: store.preferences.favoriteSessionIDs(for: store.selectedAgent).contains(session.id)
                            ? "star.fill" : "star"
                    )
                    .foregroundStyle(
                        store.preferences.favoriteSessionIDs(for: store.selectedAgent).contains(session.id)
                            ? Color.orange : Color.secondary)
                }
                .buttonStyle(.borderless).help("收藏 / 取消收藏（⇧⌘D）").accessibilityLabel("收藏或取消收藏会话")
                Button {
                    showingInfo.toggle()
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless).help("会话详情").accessibilityLabel("会话详情")
                .popover(isPresented: $showingInfo) { SessionInfoView(session: session, store: store) }
            }
            .font(.system(size: 12))
            Text(session.displayTitle).font(.system(size: 23, weight: .bold)).lineLimit(2).textSelection(.enabled)
            HStack(spacing: 12) {
                if !session.model.isEmpty { Label(session.model, systemImage: "cpu").lineLimit(1) }
                if !session.branch.isEmpty { Label(session.branch, systemImage: "arrow.triangle.branch").lineLimit(1) }
                if session.isArchived { Label("已归档", systemImage: "archivebox") }
                if session.isSubagent { Label("子代理", systemImage: "person.2") }
                Spacer(minLength: 0)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if store.selectedAgentCapabilities.contains(.resume) {
                    Button {
                        store.resume(session)
                    } label: {
                        Label(
                            store.isLaunching ? L10n.string("正在打开…") : L10n.string("继续会话"),
                            systemImage: "arrow.turn.up.right"
                        )
                        .padding(.horizontal, 3)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(
                        store.isLaunching || store.isMutatingSession
                    )
                    .help(L10n.string("在 %@ 中恢复此会话（⌘↩）", store.preferences.terminal.name))
                    Button {
                        store.copyResumeCommand(session)
                    } label: {
                        Label("复制继续会话命令", systemImage: "doc.on.doc")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered).help("复制继续会话命令")
                    .accessibilityLabel("复制继续会话命令")
                }
                Button {
                    store.copy(session.id, message: L10n.string("已复制会话 ID"))
                } label: {
                    Label("复制会话 ID", systemImage: "number")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered).disabled(store.isDeletionInteractionLocked)
                .help("复制会话 ID")
                .accessibilityLabel("复制会话 ID")
                Button {
                    store.openTerminal(session.projectPath)
                } label: {
                    Label("打开终端", systemImage: "terminal")
                }
                .buttonStyle(.bordered).disabled(store.isLaunching || store.isMutatingSession)
                .help(L10n.string("在 %@ 中打开项目目录（⇧⌘T）", store.preferences.terminal.name))
                Button {
                    store.revealProject(session.projectPath)
                } label: {
                    Label("Finder", systemImage: "folder")
                }
                .buttonStyle(.bordered).help("在 Finder 中显示项目目录")
                .accessibilityLabel("在 Finder 中显示项目目录")
                Spacer(minLength: 0)
                Menu {
                    if store.selectedAgentCapabilities.contains(.toolMessages) {
                        Toggle("显示工具调用", isOn: $store.includeTools)
                        Divider()
                    }
                    Button("导出当前已加载对话…", action: store.exportTranscript).disabled(store.transcript.messages.isEmpty)
                    Button("刷新对话") { Task { await store.loadTranscript(forceRefresh: true) } }
                        .disabled(store.isMutatingSession)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多会话操作")
            }
            .font(.system(size: 12)).controlSize(.regular)
            if store.selectedAgentCapabilities.contains(.archive)
                || store.selectedAgentCapabilities.contains(.delete)
            {
                HStack(spacing: 8) {
                    if store.selectedAgentCapabilities.contains(.archive) {
                        Button {
                            Task { await store.setSessionArchived(session, archived: !session.isArchived) }
                        } label: {
                            if store.archivingSessionID == session.id {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.mini)
                                    Text(
                                        store.isRestoringSession
                                            ? L10n.string("正在取消归档…") : L10n.string("正在归档…")
                                    )
                                }
                            } else {
                                Label(
                                    session.isArchived ? "取消归档" : "归档",
                                    systemImage: session.isArchived ? "tray.and.arrow.up" : "archivebox")
                            }
                        }
                        .disabled(!store.canArchiveSession)
                        .help(Self.archiveHelp(for: store.selectedAgent, isArchived: session.isArchived))
                    }
                    if store.selectedAgentCapabilities.contains(.delete) {
                        Button(role: .destructive) {
                            store.requestSessionDeletion(session)
                        } label: {
                            if store.deletingSessionID == session.id {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.mini)
                                    Text("正在删除…")
                                }
                            } else {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .disabled(!store.canDeleteSession)
                        .help(Self.deletionHelp(for: store.selectedAgent, isBatchSelecting: store.isBatchSelecting))
                        .accessibilityLabel(
                            store.deletingSessionID == session.id
                                ? L10n.string("正在删除会话") : L10n.string("删除会话")
                        )
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(.bordered).font(.system(size: 12)).controlSize(.regular)
            }
        }
        .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 21)
    }

    private var conversation: some View {
        TranscriptConversationView(
            transcript: store.transcript, isLoading: store.isLoadingTranscript,
            isDemo: store.isDemo, canLoadEarlier: store.canLoadEarlierMessages,
            loadEarlier: { Task { await store.loadEarlierMessages() } }, copy: store.copy
        )
        .id(store.selectedSessionID)
        .environment(\.assistantAgentName, AgentSwitcher.title(for: store.selectedAgent))
    }

    static func deletionHelp(for agent: AgentID, isBatchSelecting: Bool) -> String {
        switch agent {
        case .codex:
            return isBatchSelecting
                ? L10n.string("永久删除此会话及其派生子会话")
                : L10n.string("永久删除此会话及其派生子会话（⌘⌫）")
        case .claudeCode:
            return L10n.string(
                "将把此 Claude Code 本地会话 JSONL 文件以及（如有）已识别的子代理记录移入 macOS 废纸篓。你可以稍后在 Finder 中恢复这些文件。")
        case .openCode:
            return L10n.string("OpenCode 会永久删除此会话及其子会话（⌘⌫）")
        }
    }

    static func archiveHelp(for agent: AgentID, isArchived: Bool) -> String {
        if agent == .openCode {
            return L10n.string(
                isArchived
                    ? "OpenCode 取消归档只更新 SessioX 本地 metadata 中此会话的记录；不会更改 OpenCode 数据，也不会自动取消子会话的归档。"
                    : "OpenCode 归档只在 SessioX 本地 metadata 中记录此会话；不会更改 OpenCode 数据，也不会自动归档子会话。")
        }
        return L10n.string(isArchived ? "将此会话移回项目会话列表" : "将此会话移到已归档列表")
    }

    static func runtimeStatusHelp(for agent: AgentID) -> String {
        switch agent {
        case .codex:
            return L10n.string(
                "状态仅代表本应用连接的 Codex App Server。Ghostty 等外部终端中的会话是否正在运行，当前无法判断；未载入不代表已停止。")
        case .claudeCode:
            return L10n.string("SessioX 没有 Claude Code 进程运行状态来源，因此无法判断该会话是否仍在运行；未载入不代表已停止。")
        case .openCode:
            return L10n.string("OpenCode 本地会话数据库只记录历史，无法据此判断其他终端或进程中的会话是否仍在运行；未载入不代表已停止。")
        }
    }
}

private struct SessionInfoView: View {
    let session: SessionRecord
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("会话详情").font(.headline)
            LabeledContent("项目目录") { Text(ProjectPath.abbreviated(session.projectPath)).textSelection(.enabled) }
            LabeledContent("会话 ID") {
                Text(session.id).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
            LabeledContent("创建时间") { Text(session.createdAt.formatted(date: .abbreviated, time: .shortened)) }
            LabeledContent("最近更新") { Text(session.updatedAt.formatted(date: .abbreviated, time: .shortened)) }
            if !session.model.isEmpty { LabeledContent("模型", value: session.model) }
            if !session.branch.isEmpty { LabeledContent("Git 分支", value: session.branch) }
            LabeledContent("会话运行状态", value: session.runtimeStatus.label)
            Text(SessionDetailView.runtimeStatusHelp(for: store.selectedAgent))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Button("复制继续会话命令") { store.copyResumeCommand(session) }
        }
        .font(.callout).padding(22).frame(width: 450)
    }
}

struct MessageView: View {
    let message: SessionMessage
    let copy: (String, String) -> Void
    @State private var visibleCharacterCount = MessagePresentation.initialCharacterCount
    @State private var toolExpanded = false
    @Environment(\.assistantAgentName) private var assistantAgentName

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Image(
                    systemName: message.role == .user
                        ? "person.crop.circle" : message.role == .assistant ? "command.circle" : "terminal"
                )
                .font(.system(size: 16)).foregroundStyle(
                    message.role == .assistant ? Color.accentColor : Color.secondary)
                Text(message.role == .assistant ? assistantAgentName : message.role.label)
                    .font(.system(size: 12, weight: .semibold))
                if message.role == .tool { Text(message.kind).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let timestamp = message.timestamp {
                    Text(timestamp.formatted(date: .omitted, time: .shortened)).font(.system(size: 10)).foregroundStyle(
                        .secondary)
                }
                Spacer()
                Button {
                    copy(message.text, "已复制消息")
                } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: 11))
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("复制消息").accessibilityLabel("复制消息")
            }
            if message.role == .tool {
                DisclosureGroup(isExpanded: $toolExpanded) {
                    SelectableTranscriptText(text: String(message.text.prefix(30_000)), style: .tool)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                } label: {
                    Text(
                        String(message.text.prefix(160)).components(separatedBy: .newlines).first
                            ?? L10n.string("工具调用")
                    ).font(.caption).lineLimit(1)
                }
            } else {
                MarkdownContent(
                    text: MessagePresentation.visibleText(message.text, limit: visibleCharacterCount), copy: copy)
                if message.text.count > visibleCharacterCount {
                    Button("继续展开（剩余 \((message.text.count - visibleCharacterCount).formatted()) 字）") {
                        visibleCharacterCount += MessagePresentation.initialCharacterCount
                    }.font(.caption)
                }
            }
        }
        .padding(message.role == .user ? 16 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if message.role == .user { RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor)) }
        }
    }
}

enum MessagePresentation {
    static let initialCharacterCount = 6_000

    static func visibleText(_ text: String, limit: Int) -> String {
        String(text.prefix(limit))
    }
}

private struct MarkdownContent: View {
    let text: String
    let copy: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(TranscriptMarkdownBlock.parse(text)) { block in
                if let language = block.language {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language.isEmpty ? L10n.string("代码") : language)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button {
                                copy(block.text, "已复制代码")
                            } label: {
                                Label("复制", systemImage: "doc.on.doc").font(.system(size: 10))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        Divider()
                        ScrollView(.horizontal) {
                            SelectableTranscriptText(text: block.text, style: .code).padding(13)
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor).opacity(0.4)))
                } else {
                    SelectableTranscriptText(text: block.text.trimmingCharacters(in: .newlines))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
