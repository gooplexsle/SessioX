import AppKit
import CodexSessionsCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: AppStore
    @State private var home = ""
    @State private var executable = ""
    @State private var showSubagents = false
    @State private var terminal: TerminalApplication = .ghostty
    @State private var isSaving = false
    @State private var isCheckingForUpdates = false
    @State private var updateCheckStatus: String?
    @State private var latestReleaseURL: URL?

    private let releaseChecker = GitHubLatestReleaseChecker()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("语言", selection: Binding(get: { store.language }, set: store.setLanguage)) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                    .accessibilityIdentifier("app-language")
                    Text(
                        store.isDemo
                            ? L10n.string("语言立即生效，演示模式下不保存。")
                            : L10n.string("立即生效并自动保存。")
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Picker("外观", selection: Binding(get: { store.appearance }, set: store.setAppearance)) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(
                        store.isDemo
                            ? L10n.string("外观立即生效，演示模式下不保存。")
                            : L10n.string("立即生效并自动保存。")
                    )
                    .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("界面")
                }

                Section {
                    Picker("默认终端", selection: $terminal) {
                        ForEach(TerminalApplication.allCases) { app in Text(app.name).tag(app) }
                    }
                    LabeledContent("安装状态") {
                        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleIdentifier) != nil
                        {
                            Label(
                                L10n.string("已检测到 %@", terminal.name), systemImage: "checkmark.circle"
                            ).foregroundStyle(.secondary)
                        } else {
                            Label(
                                L10n.string("未找到 %@", terminal.name), systemImage: "exclamationmark.triangle"
                            ).foregroundStyle(.orange)
                        }
                    }
                    Text("新建会话、继续会话和打开项目目录都会使用所选终端。")
                        .font(.caption).foregroundStyle(.secondary)
                    if terminal == .ghostty {
                        Text("优先在 Ghostty 现有窗口中新开标签页；没有窗口时才新建窗口。首次使用需要允许 macOS 自动化权限。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("终端")
                }

                Section {
                    LabeledContent("Codex 数据目录") {
                        HStack {
                            TextField("默认：~/.codex 或 CODEX_HOME", text: $home)
                            Button("选择…") { chooseDirectory() }
                        }
                    }
                    LabeledContent("Codex CLI") {
                        HStack {
                            TextField("自动检测 codex", text: $executable)
                            Button("选择…") { chooseExecutable() }
                        }
                    }
                    Text(
                        L10n.string(
                            "CLI：%@",
                            store.resolvedExecutable() ?? L10n.string("未检测到，请安装或手动选择")
                        )
                    )
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Toggle("显示子代理会话", isOn: $showSubagents)
                } header: {
                    Text("会话数据")
                }

                Section {
                    Text(
                        "会话通过本机 Codex 官方 App Server API 读取，项目按会话工作目录归类，也可手动添加项目文件夹。会话列表在启动时或手动刷新时更新。应用不直接读取 Codex 内部数据库，也不轮询监测。收藏和应用设置单独保存在应用支持目录。"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Text(
                        "外部终端会话的运行状态无法可靠判断。继续会话使用官方 codex resume 命令；Ghostty 使用官方标签页自动化接口，Terminal 和 iTerm2 使用一次性命令文件打开。"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("数据与能力范围")
                }

                Section {
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        if isCheckingForUpdates {
                            Label("正在检查…", systemImage: "arrow.triangle.2.circlepath")
                        } else {
                            Label("检查更新…", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isCheckingForUpdates)
                    .accessibilityIdentifier("check-for-updates")

                    if let updateCheckStatus {
                        Text(updateCheckStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("update-check-status")
                    }

                    if let latestReleaseURL {
                        Link(destination: latestReleaseURL) {
                            Label("打开 GitHub Release", systemImage: "arrow.up.right.square")
                        }
                        .accessibilityIdentifier("open-github-release")
                    }

                    Text("检查公开 GitHub Release，不会自动下载或安装。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("软件更新")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(
                    store.isDemo
                        ? L10n.string("演示模式下不保存设置")
                        : L10n.string("SessioX · %@", applicationVersion)
                )
                .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(isSaving ? "正在保存…" : "保存设置") {
                    guard !store.isDeletionInteractionLocked else { return }
                    isSaving = true
                    Task {
                        await store.applySettings(
                            home: home, executable: executable,
                            showSubagents: showSubagents, terminal: terminal)
                        isSaving = false
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(isSaving)
            }
            .padding(18)
        }
        .frame(width: 650, height: 660)
        .disabled(store.isDeletionInteractionLocked)
        .onAppear {
            home = store.preferences.codexHomePath
            executable = store.preferences.codexExecutablePath
            showSubagents = store.preferences.showSubagents
            terminal = store.preferences.terminal
        }
    }

    private var applicationVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L10n.string("开发版")
    }

    @MainActor
    private func checkForUpdates() async {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        updateCheckStatus = L10n.string("正在查询 GitHub 最新版本…")
        latestReleaseURL = nil
        defer { isCheckingForUpdates = false }

        do {
            let result = try await releaseChecker.check(currentVersion: applicationVersion)
            switch result {
            case let .updateAvailable(release):
                updateCheckStatus = L10n.string(
                    "发现新版本 %@（当前版本 %@）。", release.version, applicationVersion)
                latestReleaseURL = release.releaseURL
            case let .noUpdate(currentVersion, latestReleaseVersion):
                updateCheckStatus = L10n.string(
                    "当前版本 %@，GitHub 最新正式版为 %@；没有可用更新。",
                    currentVersion, latestReleaseVersion)
            case .noRelease:
                updateCheckStatus = L10n.string("GitHub 上还没有可用的正式版。")
            case let .prereleaseIgnored(version):
                updateCheckStatus = L10n.string(
                    "忽略预发布版本 %@；此检查只提供正式版。", version)
            }
        } catch is CancellationError {
            updateCheckStatus = nil
        } catch let failure as GitHubReleaseCheckFailure {
            switch failure {
            case .timedOut:
                updateCheckStatus = L10n.string("检查更新超时，请稍后重试。")
            case .rateLimited:
                updateCheckStatus = L10n.string("GitHub API 请求过于频繁，请稍后重试。")
            case let .httpStatus(status):
                updateCheckStatus = L10n.string("GitHub 返回错误（HTTP %ld）。", status)
            case .networkFailure:
                updateCheckStatus = L10n.string("无法连接 GitHub，请检查网络后重试。")
            case .invalidResponse:
                updateCheckStatus = L10n.string("无法读取 GitHub Release 信息。")
            case .unsupportedVersion:
                updateCheckStatus = L10n.string("当前版本号格式无法比较。")
            }
        } catch {
            updateCheckStatus = L10n.string("检查更新失败，请稍后重试。")
        }
    }

    private func chooseDirectory() {
        guard !store.isDeletionInteractionLocked else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.string("选择 Codex 数据目录")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = store.codexHome
        if panel.runModal() == .OK, !store.isDeletionInteractionLocked, let url = panel.url { home = url.path }
    }

    private func chooseExecutable() {
        guard !store.isDeletionInteractionLocked else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.string("选择 codex 可执行文件")
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, !store.isDeletionInteractionLocked, let url = panel.url { executable = url.path }
    }
}
