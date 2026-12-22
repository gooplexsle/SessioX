import AppKit
import CodexSessionsCore
import SwiftUI

struct ProjectSidebar: View {
    @ObservedObject var store: AppStore
    @StateObject private var branchStore: ProjectGitBranchStore
    @State private var pendingProjectRemoval: ProjectRecord?
    @State private var projectSearchText = ""
    @State private var lastBranchRefreshRequest: ProjectBranchRefreshRequest?
    @Environment(\.scenePhase) private var scenePhase

    init(store: AppStore, branchReader: any ProjectGitBranchReading = ProjectGitBranchReader()) {
        self.store = store
        _branchStore = StateObject(wrappedValue: ProjectGitBranchStore(reader: branchReader))
    }

    var body: some View {
        let projects = ProjectSearch.filter(store.projects, query: projectSearchText)
        let missingProjects = store.isDemo ? [] : projects.filter { !$0.exists }
        let availableProjects = projects.filter { store.isDemo || $0.exists }
        let favoriteProjects = availableProjects.filter(\.isFavorite)
        let otherProjects = availableProjects.filter { !$0.isFavorite }
        let branchRefreshRequest = ProjectBranchRefreshRequest(
            agent: store.selectedAgent, paths: projects.map { ProjectPath.canonical($0.path) }.sorted(),
            revision: store.refreshRevision, isActive: scenePhase == .active)

        VStack(spacing: 0) {
            projectSearchField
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
                if !missingProjects.isEmpty {
                    Section("目录缺失") {
                        ForEach(missingProjects) { project in projectRow(project) }
                    }
                }
                if !favoriteProjects.isEmpty {
                    Section("收藏项目") { ForEach(favoriteProjects) { project in projectRow(project) } }
                }
                Section("项目文件夹") {
                    if projects.isEmpty, ProjectSearch.hasQuery(projectSearchText) {
                        VStack(alignment: .leading, spacing: 7) {
                            Label("没有匹配的项目", systemImage: "folder.badge.questionmark")
                                .foregroundStyle(.secondary)
                            Button("清除搜索") { projectSearchText = "" }
                                .buttonStyle(.link)
                        }
                        .padding(.vertical, 5)
                    } else {
                        ForEach(otherProjects) { project in projectRow(project) }
                    }
                }
            }
            .listStyle(.sidebar)
            .alert(item: $pendingProjectRemoval) { project in
                let removalMessage =
                    store.selectedAgent == .openCode
                    ? "“\(project.name)”将从 SessioX 项目侧栏移除，项目收藏会清除，会话收藏会保留。仍可在全部会话和已归档中查看 OpenCode 会话，也可从会话菜单重新显示项目。不会删除项目文件夹，也不会从 OpenCode SQLite 数据库删除会话或对话。"
                    : "“\(project.name)”将从项目侧栏移除，项目收藏会清除，会话收藏会保留。会话仍可在全部会话和已归档中查看，也可从会话菜单重新显示项目。不会删除项目文件夹或 Codex 会话历史。"
                return Alert(
                    title: Text("从 SessioX 移除项目？"),
                    message: Text(removalMessage),
                    primaryButton: .destructive(Text("从侧栏移除")) { store.removeProject(project.path) },
                    secondaryButton: .cancel()
                )
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Button(action: store.chooseProjectFolder) {
                    Label("添加项目", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(!store.canAddProject)
                .help("选择文件夹添加到项目侧栏")
                .accessibilityLabel("添加项目")
                .accessibilityIdentifier("add-project")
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
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .onChange(of: store.selectedAgent) { _, _ in projectSearchText = "" }
        .task(id: branchRefreshRequest) {
            guard branchRefreshRequest.isActive else { return }
            let forceRefresh =
                lastBranchRefreshRequest.map {
                    $0.agent == branchRefreshRequest.agent && $0.revision != branchRefreshRequest.revision
                } ?? false
            lastBranchRefreshRequest = branchRefreshRequest
            await refreshBranches(paths: branchRefreshRequest.paths, forceRefresh: forceRefresh)
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await refreshBranches(paths: branchRefreshRequest.paths, forceRefresh: false)
            }
        }
    }

    private var projectSearchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索项目名称或路径", text: $projectSearchText)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("project-search")
            if !projectSearchText.isEmpty {
                Button {
                    projectSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.string("清除搜索"))
                .accessibilityLabel(L10n.string("清除搜索"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func refreshBranches(paths: [String], forceRefresh: Bool) async {
        for path in paths {
            guard !Task.isCancelled else { return }
            await branchStore.refresh(path: path, forceRefresh: forceRefresh)
        }
    }

    private var statusText: String {
        if store.isRefreshingAfterDeletion { return L10n.string("正在更新会话列表…") }
        if let progress = store.deletionProgressText { return progress }
        if store.isDeletingSession { return L10n.string("正在删除会话…") }
        if store.archivingSessionID != nil {
            return store.isRestoringSession ? L10n.string("正在取消归档…") : L10n.string("正在归档会话…")
        }
        if store.isLoading { return L10n.string("正在读取会话…") }
        return L10n.string("%ld 个项目 · %ld 个会话", store.projects.count, store.activeSessionCount)
    }

    private func projectRow(_ project: ProjectRecord) -> some View {
        let archivedSessionCount = project.archivedSessionCount
        let isMissingProject = !project.exists && !store.isDemo

        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: project.exists || store.isDemo ? "folder" : "folder.badge.questionmark")
                .foregroundStyle(project.exists || store.isDemo ? Color.accentColor : Color.orange).padding(.top, 2)
                .accessibilityLabel(isMissingProject ? L10n.string("项目目录已不存在") : project.name)
                .accessibilityIdentifier(isMissingProject ? "missing-project-directory" : "project-directory")
                .help(isMissingProject ? L10n.string("项目目录已不存在") : project.path)
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name)
                    .lineLimit(1)
                    .foregroundStyle(isMissingProject ? Color.secondary : Color.primary)
                if isMissingProject {
                    Text(L10n.string("缺失"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.orange)
                }
                Text(ProjectPath.abbreviated(URL(fileURLWithPath: project.path).deletingLastPathComponent().path))
                    .font(.system(size: 10))
                    .foregroundStyle(isMissingProject ? Color.secondary.opacity(0.75) : Color.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if let branch = branchSubtitle(for: project) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(branch).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .help(branch)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.string("Git 分支"))
                    .accessibilityValue(branch)
                }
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
            if project.sessionCount == 0, archivedSessionCount > 0 {
                Label(archivedSessionCount.formatted(), systemImage: "archivebox")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().padding(.top, 1)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel(L10n.string("%ld 个已归档会话", archivedSessionCount))
                    .help(L10n.string("%ld 个已归档会话", archivedSessionCount))
            } else {
                Text(project.sessionCount.formatted()).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .padding(.top, 1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if isMissingProject, project.sessionCount + archivedSessionCount > 0 {
                Button(role: .destructive) {
                    _ = store.requestMissingProjectSessionDeletion(path: project.path)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(
                    !store.canDeleteSession || store.isLoading || store.isMutatingSession || store.errorMessage != nil
                )
                .accessibilityLabel(L10n.string("删除此缺失项目的全部会话"))
                .accessibilityIdentifier("delete-missing-project-sessions")
                .help(
                    L10n.string("删除此目录已不存在的项目关联的全部会话；全部成功后从侧栏移除项目。"))
            }
            if !isMissingProject {
                Button(role: .destructive) {
                    pendingProjectRemoval = project
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.borderless)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(store.isLoading || store.isMutatingSession)
                .accessibilityLabel(L10n.string("从项目侧栏移除 %@", project.name))
                .accessibilityIdentifier("remove-project")
                .help(L10n.string("从 SessioX 项目侧栏移除"))
            }
        }
        .frame(minWidth: 173, maxWidth: .infinity, alignment: .leading)
        .modifier(ProjectSidebarRowDiagnostics(store: store, project: project))
        .padding(.vertical, 6).tag(SidebarSelection.project(project.path))
        .help(project.path)
        .contextMenu {
            let isFavorite = store.preferences.favoriteProjectPaths(for: store.selectedAgent).contains(project.path)
            if isMissingProject {
                Button(L10n.string("从项目侧栏移除 %@", project.name), systemImage: "minus.circle", role: .destructive) {
                    pendingProjectRemoval = project
                }
                .disabled(store.isLoading || store.isMutatingSession)
            }
            Button(
                L10n.string(isFavorite ? "取消收藏" : "收藏此项目"),
                systemImage: isFavorite ? "star.slash" : "star"
            ) {
                store.toggleProjectFavorite(project.path)
            }
            .disabled(store.isLoading || store.isMutatingSession)
            Button(L10n.string("在 %@ 中打开", store.preferences.terminal.name), systemImage: "terminal") {
                store.openTerminal(project.path)
            }
            .disabled(store.isLaunching || store.isMutatingSession)
        }
        .task(id: ProjectPath.canonical(project.path)) {
            await branchStore.refresh(path: project.path)
        }
    }

    private func branchSubtitle(for project: ProjectRecord) -> String? {
        switch branchStore.state(for: project.path) {
        case let .branch(name): return name
        case let .detached(hash): return L10n.string("分离 HEAD · %@", hash)
        case .loading, .unavailable, nil: return nil
        }
    }
}

private struct ProjectBranchRefreshRequest: Equatable {
    let agent: AgentID
    let paths: [String]
    let revision: Int
    let isActive: Bool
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
