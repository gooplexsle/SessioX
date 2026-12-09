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
                Button(action: store.newSession) { Label("新建会话", systemImage: "square.and.pencil") }
                    .help("在当前项目新建 Codex 会话（⌘N）")
                    .disabled(
                        store.isLaunching || store.isMutatingSession || isDeletionInteractionBlocked
                            || (store.selectedProject == nil && store.selectedSession == nil))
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
        .alert(
            alertTitle,
            isPresented: Binding(
                get: {
                    !isDeletionInteractionBlocked && !isAttachedThreadDetailsVisible
                        && (store.pendingSessionDeletion != nil || store.errorMessage != nil)
                },
                set: { if !$0 && !isDeletionInteractionBlocked { store.dismissAlertPresentation() } }
            )
        ) {
            if let confirmation = store.pendingSessionDeletion {
                Button("取消", role: .cancel) { store.dismissAlert() }
                    .keyboardShortcut(.cancelAction)
                Button(
                    confirmation.isAttachedThread
                        ? "永久删除附属会话"
                        : confirmation.sessions.count > 1 ? "永久删除 \(confirmation.sessions.count) 个会话" : "永久删除",
                    role: .destructive
                ) {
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
                    Button(store.sessionDeletionRecovery != nil ? "稍后" : "关闭", role: .cancel) { store.dismissAlert() }
                    Button("刷新列表") { Task { await store.refreshAfterSessionDeletion() } }
                        .disabled(store.isLoading || store.isMutatingSession)
                } else {
                    Button("好", role: .cancel) { store.dismissAlert() }
                }
            }
        } message: {
            if let confirmation = store.pendingSessionDeletion {
                Text(deletionConfirmationMessage(confirmation))
            } else if let details = store.attachedThreadDeletionDetails {
                Text(
                    "\(store.errorMessage ?? details.message)\n\n阻塞会话 ID：\(details.blockingThreadIDs.joined(separator: "\n"))\n\n请先单独处理附属会话，再重试原会话。"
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

    private var alertTitle: String {
        if let confirmation = store.pendingSessionDeletion {
            if confirmation.isAttachedThread { return "永久删除此附属会话？" }
            return confirmation.sessions.count > 1 ? "永久删除 \(confirmation.sessions.count) 个会话？" : "永久删除会话？"
        }
        return store.sessionDeletionRecovery?.title
            ?? (store.attachedThreadDeletionDetails == nil ? "操作未完成" : "附属会话阻止了删除")
    }

    private func deletionConfirmationMessage(_ confirmation: SessionDeletionRequest) -> String {
        let sessions = confirmation.sessions
        guard let session = sessions.first else { return "" }
        if sessions.count > 1 {
            let titles = sessions.prefix(3).map { "• \(confirmationTitle($0, limit: 60))" }.joined(separator: "\n")
            let remaining = sessions.count > 3 ? "\n另有 \(sessions.count - 3) 个选中会话。" : ""
            let projectDescription: String
            let projectPaths = Set(sessions.map(\.projectPath))
            if let projectPath = projectPaths.first, projectPaths.count == 1 {
                projectDescription = "项目：\(projectPath)"
            } else {
                projectDescription = "范围：已归档会话（多个项目）"
            }
            return """
                \(projectDescription)
                已选中 \(sessions.count) 个会话：
                \(titles)\(remaining)

                将永久删除这些选中会话及其派生子会话的历史记录，此操作无法撤销。项目文件不会被删除。
                """
        }
        let attachedMessage = confirmation.isAttachedThread ? "\n\n原会话需要另行确认删除；如仍有其他附属会话，Codex 会继续提示。" : ""
        return """
            会话：\(confirmationTitle(session, limit: 100))
            项目：\(session.projectPath)
            会话 ID：\(session.id)

            将永久删除此会话及其派生子会话的历史记录，此操作无法撤销。项目文件不会被删除。\(attachedMessage)
            """
    }

    private func confirmationTitle(_ session: ThreadMetadata, limit: Int) -> String {
        let title = session.displayTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.count > limit ? String(title.prefix(limit)) + "…" : title
    }
}

struct AttachedThreadDetailsView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("先处理附属会话").font(.title2.weight(.semibold))
                Text("请先单独处理以下附属会话，再返回原会话重试。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ScrollView {
                if let details = store.attachedThreadDeletionDetails {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(details.blockingThreadIDs, id: \.self) { identifier in
                            VStack(alignment: .leading, spacing: 10) {
                                if let metadata = details.metadata[identifier] {
                                    Text(metadata.displayTitle).font(.headline).textSelection(.enabled)
                                    Text("项目：\(metadata.projectPath)").font(.callout).textSelection(.enabled)
                                }
                                Text("会话 ID：\(identifier)")
                                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                if let error = details.metadataErrors[identifier] {
                                    Label("无法读取会话信息：\(error)", systemImage: "exclamationmark.triangle")
                                        .font(.callout).textSelection(.enabled)
                                }
                                HStack {
                                    Button("复制阻塞会话 ID") { store.copy(identifier, message: "已复制阻塞会话 ID") }
                                    Spacer(minLength: 12)
                                    Button("删除此附属会话…", role: .destructive) {
                                        store.requestAttachedThreadDeletion(id: identifier)
                                    }
                                    .disabled(!store.canDeleteAttachedThread(id: identifier))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("原始错误").font(.subheadline.weight(.semibold))
                            Text(details.message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                if store.isLoadingAttachedThreadMetadata {
                    ProgressView().controlSize(.small)
                    Text("正在读取会话信息…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button("刷新信息") { Task { await store.loadAttachedThreadMetadata() } }
                    .disabled(store.isLoadingAttachedThreadMetadata)
                Button("关闭", action: store.dismissAttachedThreadDetails).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 600, height: 540)
        .task { await store.loadAttachedThreadMetadata() }
    }
}

private struct DeletionProgressView: View {
    @ObservedObject var store: AppStore
    @State private var progressText = "正在删除会话…"
    @AccessibilityFocusState private var progressFocused: Bool

    var body: some View {
        VStack(spacing: 20) {
            ProgressView().controlSize(.large).accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(progressText).font(.headline).monospacedDigit()
                Text("请稍候，完成后即可继续操作。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(minWidth: 320, minHeight: 180)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(progressText)
        .accessibilityValue("请稍候，完成后即可继续操作。")
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityFocused($progressFocused)
        .accessibilityIdentifier("deletionProgress")
        .onAppear { progressFocused = true }
        .onChange(of: store.deletionProgressText, initial: true) { _, progress in
            if let progress { progressText = progress }
        }
    }
}

struct ProjectSidebar: View {
    @ObservedObject var store: AppStore
    @State private var pendingProjectRemoval: ProjectRecord?

    var body: some View {
        VStack(spacing: 0) {
            List(
                selection: Binding<SidebarSelection?>(
                    get: { store.navigation }, set: { if let value = $0 { store.navigate(value) } })
            ) {
                Section("资料库") {
                    ForEach(SessionScope.allCases) { scope in
                        HStack {
                            Label(scope.title, systemImage: scope.symbol)
                            Spacer(minLength: 4)
                            Text(store.count(for: scope).formatted()).font(.caption).monospacedDigit().foregroundStyle(
                                .secondary)
                        }
                        .tag(SidebarSelection.scope(scope))
                        .padding(.vertical, 3)
                    }
                }
                let favorites = store.projects.filter(\.isFavorite)
                if !favorites.isEmpty {
                    Section("收藏项目") { ForEach(favorites) { project in projectRow(project) } }
                }
                Section("项目文件夹") {
                    ForEach(store.projects.filter { !$0.isFavorite }) { project in projectRow(project) }
                }
            }
            .listStyle(.sidebar)
            .alert(item: $pendingProjectRemoval) { project in
                Alert(
                    title: Text("从 SessioX 移除项目？"),
                    message: Text(
                        "“\(project.name)”将从项目侧栏移除，项目收藏会清除，会话收藏会保留。会话仍可在全部会话和已归档中查看，也可从会话菜单重新显示项目。不会删除项目文件夹或 Codex 会话历史。"
                    ),
                    primaryButton: .destructive(Text("从侧栏移除")) { store.removeProject(project.path) },
                    secondaryButton: .cancel()
                )
            }
            Divider()
            HStack(spacing: 7) {
                if store.isLoading || store.isMutatingSession {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "internaldrive").foregroundStyle(.secondary)
                }
                Text(statusText)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 0)
                SettingsLink { Image(systemName: "gearshape") }.buttonStyle(.plain).help("设置（⌘,）")
                    .disabled(store.isDeletionInteractionLocked)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private var statusText: String {
        if store.isRefreshingAfterDeletion { return "正在更新会话列表…" }
        if let progress = store.deletionProgressText { return progress }
        if store.isDeletingSession { return "正在删除会话…" }
        if store.archivingSessionID != nil {
            return store.isRestoringSession ? "正在取消归档…" : "正在归档会话…"
        }
        if store.isLoading { return "正在读取会话…" }
        return "\(store.projects.count) 个项目 · \(store.activeSessionCount) 个会话"
    }

    private func projectRow(_ project: ProjectRecord) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: project.exists || store.isDemo ? "folder" : "folder.badge.questionmark")
                .foregroundStyle(project.exists || store.isDemo ? Color.accentColor : Color.secondary).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).lineLimit(1)
                Text(ProjectPath.abbreviated(URL(fileURLWithPath: project.path).deletingLastPathComponent().path))
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ProjectSidebarLayoutPreference.self,
                        value: ProjectSidebarLayoutMetrics(textSize: geometry.size))
                }
            }
            if project.sessionCount == 0, store.archivedSessionCount(in: project.path) > 0 {
                let archivedCount = store.archivedSessionCount(in: project.path)
                Label(archivedCount.formatted(), systemImage: "archivebox")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().padding(.top, 1)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("\(archivedCount) 个已归档会话")
                    .help("\(archivedCount) 个已归档会话")
            } else {
                Text(project.sessionCount.formatted()).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .padding(.top, 1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Button(role: .destructive) {
                pendingProjectRemoval = project
            } label: {
                Image(systemName: "minus.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(store.isLoading || store.isMutatingSession)
            .accessibilityLabel("从项目侧栏移除 \(project.name)")
            .help("从 SessioX 项目侧栏移除")
        }
        .frame(minWidth: 173, maxWidth: .infinity, alignment: .leading)
        .modifier(ProjectSidebarRowDiagnostics(store: store, project: project))
        .padding(.vertical, 6).tag(SidebarSelection.project(project.path))
        .help(project.path)
        .contextMenu {
            Button("在 \(store.preferences.terminal.name) 中打开", systemImage: "terminal") {
                store.openTerminal(project.path)
            }
            .disabled(store.isLaunching || store.isMutatingSession)
        }
    }
}

private struct ProjectSidebarLayoutMetrics: Equatable {
    var rowSize: CGSize?
    var textSize: CGSize?
}

private struct ProjectSidebarLayoutPreference: PreferenceKey {
    static var defaultValue = ProjectSidebarLayoutMetrics()

    static func reduce(value: inout ProjectSidebarLayoutMetrics, nextValue: () -> ProjectSidebarLayoutMetrics) {
        let next = nextValue()
        value.rowSize = next.rowSize ?? value.rowSize
        value.textSize = next.textSize ?? value.textSize
    }
}

private struct ProjectSidebarRowDiagnostics: ViewModifier {
    let store: AppStore
    let project: ProjectRecord
    @Environment(\.colorScheme) private var colorScheme
    @State private var lastMetrics = ProjectSidebarLayoutMetrics()
    @State private var lastColorScheme: ColorScheme?
    @State private var recordedEvents = 0

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: ProjectSidebarLayoutPreference.self,
                        value: ProjectSidebarLayoutMetrics(rowSize: geometry.size))
                }
            }
            .onPreferenceChange(ProjectSidebarLayoutPreference.self, perform: record)
            .onChange(of: colorScheme) { _, _ in record(lastMetrics) }
    }

    private func record(_ metrics: ProjectSidebarLayoutMetrics) {
        guard let rowSize = metrics.rowSize, let textSize = metrics.textSize,
            recordedEvents < 8, metrics != lastMetrics || colorScheme != lastColorScheme
        else { return }
        lastMetrics = metrics
        lastColorScheme = colorScheme
        recordedEvents += 1
        store.recordProjectLayout(
            project: project, rowSize: rowSize, textSize: textSize,
            colorScheme: colorScheme == .dark ? "dark" : "light")
    }
}

struct SessionListView: View {
    @ObservedObject var store: AppStore
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(store.pageTitle).font(.system(size: 21, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(store.visibleSessions.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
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
                if store.isBatchSelecting { batchSelectionActions }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(18)
            Divider()
            if store.isLoading && store.sessions.isEmpty {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("正在发现项目与会话…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.visibleSessions.isEmpty {
                ContentUnavailableView {
                    Label(
                        store.search.isEmpty ? (showingArchived ? "暂无已归档会话" : "还没有会话") : "未找到会话",
                        systemImage: store.search.isEmpty
                            ? (showingArchived ? "archivebox" : "bubble.left") : "magnifyingglass")
                } description: {
                    Text(
                        store.search.isEmpty
                            ? (showingArchived ? "归档后的会话会显示在这里，可随时取消归档或永久删除。" : "在终端的项目目录使用 Codex 后，点按刷新读取会话。")
                            : "试试其他关键词，或清除搜索。")
                } actions: {
                    if store.search.isEmpty {
                        Button("刷新会话") { Task { await store.refresh() } }.disabled(
                            store.isLoading || store.isMutatingSession)
                    } else {
                        Button("清除搜索") { store.search = "" }
                    }
                    SettingsLink { Text("检查 Codex 设置") }
                        .disabled(store.isDeletionInteractionLocked)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $store.selectedSessionID) {
                    ForEach(store.visibleSessions) { session in
                        HStack(alignment: .top, spacing: 9) {
                            if store.isBatchSelecting {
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
                                session: session, isFavorite: store.preferences.favoriteSessions.contains(session.id),
                                showProject: store.selectedProject == nil, operationText: operationText(for: session))
                        }
                        .tag(session.id)
                        .listRowInsets(EdgeInsets(top: 13, leading: 14, bottom: 13, trailing: 14))
                        .contextMenu {
                            Button("继续会话", systemImage: "arrow.turn.up.right") { store.resume(session) }
                                .disabled(store.isLaunching || store.isMutatingSession)
                            Button(
                                store.preferences.favoriteSessions.contains(session.id) ? "取消收藏" : "收藏会话",
                                systemImage: store.preferences.favoriteSessions.contains(session.id)
                                    ? "star.slash" : "star"
                            ) {
                                store.toggleFavorite(session)
                            }
                            Button {
                                Task { await store.setSessionArchived(session, archived: !session.isArchived) }
                            } label: {
                                Label(
                                    session.isArchived ? "取消归档" : "归档会话",
                                    systemImage: session.isArchived ? "tray.and.arrow.up" : "archivebox")
                            }
                            .disabled(!store.canArchiveSession)
                            if store.isProjectRemoved(session.projectPath) {
                                Divider()
                                Button("显示项目", systemImage: "folder") {
                                    store.restoreProject(session.projectPath, selecting: session)
                                }
                            }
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

    private var canShowBatchSelection: Bool {
        store.selectedProject != nil || store.scope == .archived
    }

    private var batchSelectionHelp: String {
        store.selectedProject == nil
            ? "选择已归档会话以批量删除"
            : "选择当前项目中的会话以批量删除"
    }

    private var batchSelectionActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                batchSelectionShortcuts
                batchDeletionButton
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) { batchSelectionShortcuts }
                batchDeletionButton
            }
        }
        .buttonStyle(.bordered).controlSize(.small)
        .font(.caption)
    }

    @ViewBuilder
    private var batchSelectionShortcuts: some View {
        Button(action: store.selectAllVisibleSessions) { Label("全选", systemImage: "checkmark.square") }
            .fixedSize()
            .disabled(!store.canBatchSelect || store.visibleSessions.isEmpty)
        Button(action: store.invertBatchSelection) { Label("反选", systemImage: "square.on.square") }
            .fixedSize()
            .disabled(!store.canBatchSelect || store.visibleSessions.isEmpty)
    }

    private var batchDeletionButton: some View {
        Button(role: .destructive, action: store.requestBatchSessionDeletion) {
            Label("删除（\(store.batchSelectedSessionIDs.count.formatted())）", systemImage: "trash")
        }
        .fixedSize()
        .disabled(!store.canDeleteSession || store.batchSelectedSessionIDs.isEmpty)
        .help("永久删除勾选的会话及其派生子会话（⌘⌫）")
        .accessibilityLabel("删除选中的 \(store.batchSelectedSessionIDs.count) 个会话")
    }

    private func operationText(for session: SessionRecord) -> String? {
        if store.deletingSessionID == session.id { return "正在删除…" }
        if store.archivingSessionID == session.id {
            return store.isRestoringSession ? "正在取消归档…" : "正在归档…"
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
