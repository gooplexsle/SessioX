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

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("默认终端", selection: $terminal) {
                        ForEach(TerminalApplication.allCases) { app in Text(app.name).tag(app) }
                    }
                    LabeledContent("安装状态") {
                        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleIdentifier) != nil
                        {
                            Label("已检测到 \(terminal.name)", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        } else {
                            Label("未找到 \(terminal.name)", systemImage: "exclamationmark.triangle").foregroundStyle(
                                .orange)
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
                    Text("CLI：\(store.resolvedExecutable() ?? "未检测到，请安装或手动选择")")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    Toggle("显示子代理会话", isOn: $showSubagents)
                } header: {
                    Text("会话数据")
                }

                Section {
                    Picker("外观", selection: Binding(get: { store.appearance }, set: store.setAppearance)) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(store.isDemo ? "外观立即生效，演示模式下不保存。" : "立即生效并自动保存。")
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("界面")
                }

                Section {
                    Text(
                        "会话通过本机 Codex 官方 App Server API 读取，项目按已有会话的工作目录自动归类，启动时或手动刷新更新列表。应用不直接读取 Codex 内部数据库，也不轮询监测。收藏和应用设置单独保存在应用支持目录。"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Text(
                        "外部终端会话的运行状态无法可靠判断。继续会话使用官方 codex resume 命令；Ghostty 使用官方标签页自动化接口，Terminal 和 iTerm2 使用一次性命令文件打开。"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("数据与能力范围")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(store.isDemo ? "演示模式下不保存设置" : "SessioX · \(applicationVersion)")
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
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
    }

    private func chooseDirectory() {
        guard !store.isDeletionInteractionLocked else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 Codex 数据目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.directoryURL = store.codexHome
        if panel.runModal() == .OK, !store.isDeletionInteractionLocked, let url = panel.url { home = url.path }
    }

    private func chooseExecutable() {
        guard !store.isDeletionInteractionLocked else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 codex 可执行文件"
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, !store.isDeletionInteractionLocked, let url = panel.url { executable = url.path }
    }
}
