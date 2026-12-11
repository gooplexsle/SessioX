import AppKit
import CodexSessionsCore
import SwiftUI

struct ProjectSidebar: View {
    @ObservedObject var store: AppStore
    @State private var pendingProjectRemoval: ProjectRecord?

    var body: some View {
        let projects = store.projects
        let favoriteProjects = projects.filter(\.isFavorite)
        let otherProjects = projects.filter { !$0.isFavorite }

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
                if !favoriteProjects.isEmpty {
                    Section("收藏项目") { ForEach(favoriteProjects) { project in projectRow(project) } }
                }
                Section("项目文件夹") {
                    ForEach(otherProjects) { project in projectRow(project) }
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

        return HStack(alignment: .top, spacing: 9) {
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
            .accessibilityLabel(L10n.string("从项目侧栏移除 %@", project.name))
            .accessibilityIdentifier("remove-project")
            .help("从 SessioX 项目侧栏移除")
        }
        .frame(minWidth: 173, maxWidth: .infinity, alignment: .leading)
        .modifier(ProjectSidebarRowDiagnostics(store: store, project: project))
        .padding(.vertical, 6).tag(SidebarSelection.project(project.path))
        .help(project.path)
        .contextMenu {
            let isFavorite = store.preferences.favoriteProjectPaths(for: store.selectedAgent).contains(project.path)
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
