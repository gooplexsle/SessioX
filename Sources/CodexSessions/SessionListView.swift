import AppKit
import CodexSessionsCore
import SwiftUI

struct SessionListView: View {
    @ObservedObject var store: AppStore
    @FocusState private var searchFocused: Bool

    var body: some View {
        let visibleSessions = store.visibleSessions
        let hasVisibleSessions = !visibleSessions.isEmpty
        let batchSelectedSessions = visibleSessions.filter { store.batchSelectedSessionIDs.contains($0.id) }
        let selectedUnarchivedCount = batchSelectedSessions.filter { !$0.isArchived }.count
        let selectedArchivedCount = batchSelectedSessions.filter(\.isArchived).count

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(store.pageTitle)
                        .font(.system(size: 21, weight: .bold))
                        .lineLimit(1)
                        .layoutPriority(1)
                    Label(
                        AgentSwitcher.title(for: store.selectedAgent),
                        systemImage: AgentSwitcher.symbol(for: store.selectedAgent)
                    )
                    .font(.system(size: 10, weight: .medium))
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(Color(nsColor: .separatorColor).opacity(0.5))
                    )
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(AgentSwitcher.title(for: store.selectedAgent))
                    .accessibilityIdentifier("session-list-current-agent")
                    Spacer(minLength: 4)
                    Text("\(visibleSessions.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                if let path = store.selectedProject {
                    Text(ProjectPath.abbreviated(path)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle).help(path)
                    Picker("项目会话范围", selection: $store.showArchivedInProject) {
                        Text("会话").tag(false)
                        Text("已归档").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .disabled(store.isLoading || store.isMutatingSession)
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索标题、首条消息或路径", text: $store.search).textFieldStyle(.plain)
                        .focused($searchFocused).accessibilityLabel("搜索当前范围的会话")
                    if !store.search.isEmpty {
                        Button {
                            store.search = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                    }
                }
                .font(.system(size: 12)).padding(8)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6).strokeBorder(
                        Color(nsColor: .separatorColor).opacity(searchFocused ? 1 : 0.5)))
                HStack {
                    if canShowBatchSelection {
                        Button(action: store.toggleBatchSelectionMode) {
                            Label(
                                store.isBatchSelecting ? "完成" : "选择",
                                systemImage: store.isBatchSelecting ? "checkmark" : "checkmark.circle")
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(!store.canBatchSelect)
                        .help(store.isBatchSelecting ? "结束批量选择" : batchSelectionHelp)
                    } else {
                        Text("会话").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Picker("排序", selection: $store.sort) {
                            ForEach(SessionSort.allCases) { Text($0.label).tag($0) }
                        }
                    } label: {
                        Label(store.sort.label, systemImage: "arrow.up.arrow.down").font(.caption)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                if store.isBatchSelecting && canShowBatchSelection {
                    batchSelectionActions(
                        hasVisibleSessions: hasVisibleSessions,
                        selectedUnarchivedCount: selectedUnarchivedCount,
                        selectedArchivedCount: selectedArchivedCount)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            Divider()
            if store.isLoading && store.sessions.isEmpty {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(loadingDescription).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !hasVisibleSessions {
                ContentUnavailableView {
                    Label(
                        store.search.isEmpty ? (showingArchived ? "暂无已归档会话" : "还没有会话") : "未找到会话",
                        systemImage: store.search.isEmpty
                            ? (showingArchived ? "archivebox" : "bubble.left") : "magnifyingglass")
                } description: {
                    if showsNewSessionAction {
                        Text(emptyProjectDescription)
                    } else {
                        Text(
                            store.search.isEmpty
                                ? (showingArchived
                                    ? archivedEmptyDescription
                                    : emptyAgentDescription)
                                : "试试其他关键词，或清除搜索。")
                    }
                } actions: {
                    if showsNewSessionAction {
                        Button(action: store.newSession) {
                            Label("新建会话", systemImage: "square.and.pencil")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isLaunching || store.isMutatingSession)
                        .help("在当前项目新建会话（⌘N）")
                        .accessibilityLabel("新建会话")
                    }
                    if store.search.isEmpty {
                        Button("刷新会话") { Task { await store.refresh() } }.disabled(
                            store.isLoading || store.isMutatingSession)
                    } else {
                        Button("清除搜索") { store.search = "" }
                    }
                    SettingsLink { Text("设置…") }
                        .disabled(store.isDeletionInteractionLocked)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $store.selectedSessionID) {
                    ForEach(visibleSessions) { session in
                        HStack(alignment: .top, spacing: 9) {
                            if store.isBatchSelecting && canShowBatchSelection {
                                Toggle(
                                    "选择会话",
                                    isOn: Binding(
                                        get: { store.batchSelectedSessionIDs.contains(session.id) },
                                        set: { _ in store.toggleBatchSelection(session) }
                                    )
                                )
                                .toggleStyle(.checkbox).labelsHidden().padding(.top, 2)
                                .disabled(!store.canBatchSelect)
                                .accessibilityLabel("选择会话：\(session.displayTitle)")
                                .accessibilityHint("加入或移出批量删除选择")
                            }
                            SessionRow(
                                session: session,
                                isFavorite: store.preferences.favoriteSessionIDs(for: store.selectedAgent).contains(
                                    session.id),
                                showProject: store.selectedProject == nil, operationText: operationText(for: session))
                        }
                        .tag(session.id)
                        .listRowInsets(EdgeInsets(top: 13, leading: 14, bottom: 13, trailing: 14))
                        .contextMenu {
                            if store.selectedAgentCapabilities.contains(.resume) {
                                Button("继续会话", systemImage: "arrow.turn.up.right") { store.resume(session) }
                                    .disabled(store.isLaunching || store.isMutatingSession)
                            }
                            Button(
                                store.preferences.favoriteSessionIDs(for: store.selectedAgent).contains(session.id)
                                    ? "取消收藏" : "收藏会话",
                                systemImage: store.preferences.favoriteSessionIDs(for: store.selectedAgent).contains(
                                    session.id)
                                    ? "star.slash" : "star"
                            ) {
                                store.toggleFavorite(session)
                            }
                            if store.selectedAgentCapabilities.contains(.archive) {
                                Button {
                                    Task { await store.setSessionArchived(session, archived: !session.isArchived) }
                                } label: {
                                    Label(
                                        session.isArchived ? "取消归档" : "归档会话",
                                        systemImage: session.isArchived ? "tray.and.arrow.up" : "archivebox")
                                }
                                .disabled(!store.canArchiveSession)
                                .help(
                                    Self.openCodeArchiveHelp(
                                        for: store.selectedAgent, isArchived: session.isArchived) ?? "")
                            }
                            if store.isProjectRemoved(session.projectPath) {
                                Divider()
                                Button("显示项目", systemImage: "folder") {
                                    store.restoreProject(session.projectPath, selecting: session)
                                }
                            }
                            if store.selectedAgentCapabilities.contains(.delete) {
                                Divider()
                                Button(role: .destructive) {
                                    store.requestSessionDeletion(session)
                                } label: {
                                    Label("删除会话…", systemImage: "trash")
                                }
                                .disabled(!store.canDeleteSession)
                            }
                        }
                    }
                }
                .listStyle(.inset).scrollContentBackground(.hidden)
            }
            if let warning = store.warnings.first {
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
                        Color(nsColor: .controlBackgroundColor))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: .focusSessionSearch)) { _ in
            if !store.isDeletionInteractionLocked { searchFocused = true }
        }
        .onChange(of: store.isDeletionInteractionLocked) { _, isLocked in
            if isLocked { searchFocused = false }
        }
    }

    private var showingArchived: Bool {
        store.selectedProject != nil ? store.showArchivedInProject : store.scope == .archived
    }

    private var showsNewSessionAction: Bool {
        store.selectedAgentCapabilities.contains(.createSession)
            && store.selectedProject != nil && !showingArchived && store.search.isEmpty
    }

    private var canShowBatchSelection: Bool {
        store.supportsBatchSelection
            && (store.selectedAgentCapabilities.contains(.archive)
                || store.selectedAgentCapabilities.contains(.delete))
    }

    private var emptyProjectDescription: String {
        if store.selectedAgent == .codex {
            return L10n.string("此项目还没有会话，点按“新建会话”在终端开始使用 Codex。")
        }
        return L10n.string(
            "此项目还没有会话，请在终端使用 %@，然后刷新会话列表。",
            AgentSwitcher.title(for: store.selectedAgent))
    }

    private var emptyAgentDescription: String {
        if store.selectedAgent == .codex {
            return L10n.string("在终端的项目目录使用 Codex 后，点按刷新读取会话。")
        }
        return L10n.string("在终端的项目目录使用 Codex 后，点按刷新读取会话。")
            .replacingOccurrences(of: "Codex", with: AgentSwitcher.title(for: store.selectedAgent))
    }

    private var archivedEmptyDescription: String {
        if store.selectedAgent == .openCode {
            return L10n.string("仅在 SessioX 中归档，不会改变 OpenCode 的会话数据。可随时取消归档。")
        }
        if store.selectedAgent == .claudeCode {
            return L10n.string("归档后的会话会显示在这里，可随时取消归档或移入废纸篓。")
        }
        return L10n.string("归档后的会话会显示在这里，可随时取消归档或永久删除。")
    }

    private var loadingDescription: String {
        if store.selectedAgent == .codex { return L10n.string("正在发现项目与会话…") }
        return L10n.string("正在读取 %@ 本地会话…", AgentSwitcher.title(for: store.selectedAgent))
    }

    private var batchSelectionHelp: String {
        store.selectedProject == nil
            ? L10n.string("选择已归档会话以批量操作")
            : L10n.string("选择当前项目中的会话以批量操作")
    }

    private func batchSelectionActions(
        hasVisibleSessions: Bool, selectedUnarchivedCount: Int, selectedArchivedCount: Int
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                batchSelectionShortcuts(hasVisibleSessions: hasVisibleSessions)
                batchArchiveButtons(
                    selectedUnarchivedCount: selectedUnarchivedCount,
                    selectedArchivedCount: selectedArchivedCount)
                if store.selectedAgentCapabilities.contains(.delete) {
                    batchDeletionButton
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    batchSelectionShortcuts(hasVisibleSessions: hasVisibleSessions)
                    batchArchiveButtons(
                        selectedUnarchivedCount: selectedUnarchivedCount,
                        selectedArchivedCount: selectedArchivedCount)
                }
                if store.selectedAgentCapabilities.contains(.delete) {
                    batchDeletionButton
                }
            }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .font(.caption)
    }

    @ViewBuilder
    private func batchSelectionShortcuts(hasVisibleSessions: Bool) -> some View {
        Button(action: store.selectAllVisibleSessions) { Label("全选", systemImage: "checkmark.square") }
            .fixedSize()
            .disabled(!store.canBatchSelect || !hasVisibleSessions)
        Button(action: store.invertBatchSelection) { Label("反选", systemImage: "square.on.square") }
            .fixedSize()
            .disabled(!store.canBatchSelect || !hasVisibleSessions)
    }

    @ViewBuilder
    private func batchArchiveButtons(selectedUnarchivedCount: Int, selectedArchivedCount: Int) -> some View {
        if store.selectedAgentCapabilities.contains(.archive) {
            if selectedUnarchivedCount > 0 {
                Button {
                    Task { await store.setBatchSessionsArchived(archived: true) }
                } label: {
                    Label("归档（\(selectedUnarchivedCount.formatted())）", systemImage: "archivebox")
                }
                .fixedSize()
                .disabled(!store.canBatchArchive)
                .help(Self.openCodeBatchArchiveHelp(for: store.selectedAgent, unarchiving: false) ?? "")
                .accessibilityLabel("归档选中的 \(selectedUnarchivedCount) 个会话")
            }
            if selectedArchivedCount > 0 {
                Button {
                    Task { await store.setBatchSessionsArchived(archived: false) }
                } label: {
                    Label("取消归档（\(selectedArchivedCount.formatted())）", systemImage: "tray.and.arrow.up")
                }
                .fixedSize()
                .disabled(!store.canBatchArchive)
                .help(Self.openCodeBatchArchiveHelp(for: store.selectedAgent, unarchiving: true) ?? "")
                .accessibilityLabel("取消归档选中的 \(selectedArchivedCount) 个会话")
            }
        }
    }

    private var batchDeletionButton: some View {
        Button(role: .destructive, action: store.requestBatchSessionDeletion) {
            Label("删除（\(store.batchSelectedSessionIDs.count.formatted())）", systemImage: "trash")
        }
        .fixedSize()
        .disabled(!store.canDeleteSession || store.batchSelectedSessionIDs.isEmpty)
        .help(batchDeletionHelp)
        .accessibilityLabel("删除选中的 \(store.batchSelectedSessionIDs.count) 个会话")
    }

    var batchDeletionHelp: String {
        if store.selectedAgent == .openCode {
            return L10n.string("OpenCode 会永久删除选中的会话以及其子会话（⌘⌫）")
        }
        if store.selectedAgent == .claudeCode {
            return L10n.string("将选中的会话及其可识别的子代理记录移入废纸篓，可在 Finder 中恢复（⌘⌫）")
        }
        return L10n.string("永久删除勾选的会话及其派生子会话（⌘⌫）")
    }

    static func openCodeArchiveHelp(for agent: AgentID, isArchived: Bool) -> String? {
        guard agent == .openCode else { return nil }
        return L10n.string(
            isArchived
                ? "OpenCode 取消归档只更新 SessioX 本地 metadata 中此会话的记录；不会更改 OpenCode 数据，也不会自动取消子会话的归档。"
                : "OpenCode 归档只在 SessioX 本地 metadata 中记录此会话；不会更改 OpenCode 数据，也不会自动归档子会话。")
    }

    static func openCodeBatchArchiveHelp(for agent: AgentID, unarchiving: Bool) -> String? {
        guard agent == .openCode else { return nil }
        return L10n.string(
            unarchiving
                ? "OpenCode 取消归档只更新 SessioX 本地 metadata 中所选会话的记录；不会更改 OpenCode 数据，也不会影响未选会话或未选子会话。"
                : "OpenCode 归档只在 SessioX 本地 metadata 中逐个记录所选会话；不会更改 OpenCode 数据，也不会影响未选会话或未选子会话。")
    }

    private func operationText(for session: SessionRecord) -> String? {
        if store.deletingSessionID == session.id { return L10n.string("正在删除…") }
        if store.archivingSessionID == session.id {
            return store.isRestoringSession ? L10n.string("正在取消归档…") : L10n.string("正在归档…")
        }
        return nil
    }
}

struct SessionRow: View {
    let session: SessionRecord
    let isFavorite: Bool
    let showProject: Bool
    let operationText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 5) {
                Text(session.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if operationText != nil { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                if isFavorite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(.orange) }
            }
            if !session.preview.isEmpty {
                Text(session.preview.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).lineSpacing(3)
            }
            HStack(spacing: 6) {
                if showProject {
                    Label(session.projectName, systemImage: "folder").lineLimit(1)
                } else if !session.branch.isEmpty {
                    Label(session.branch, systemImage: "arrow.triangle.branch").lineLimit(1)
                }
                Spacer(minLength: 4)
                if let operationText {
                    Text(operationText).accessibilityHidden(true)
                } else {
                    Text(session.updatedAt, style: .relative).lineLimit(1)
                }
                if session.isSubagent { Image(systemName: "person.2").help("子代理会话") }
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityValue(operationText ?? "")
    }
}
