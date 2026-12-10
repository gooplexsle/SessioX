import CodexSessionsCore
import SwiftUI

struct TranscriptConversationView: View {
    let transcript: Transcript
    let isLoading: Bool
    let isDemo: Bool
    let canLoadEarlier: Bool
    let loadEarlier: () -> Void
    let copy: (String, String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Group {
                    if isDemo {
                        Label("演示数据 · 不会读取或启动你的真实会话", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(transcript.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if isLoading && transcript.messages.isEmpty {
                        VStack(spacing: 14) {
                            ProgressView()
                            Text("正在读取对话…").font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 80)
                    } else if transcript.messages.isEmpty {
                        ContentUnavailableView(
                            L10n.string(
                                transcript.hasEarlierMessages ? "本页没有可显示的消息" : "暂无可显示的消息"), systemImage: "text.bubble",
                            description: Text(
                                L10n.string(
                                    transcript.hasEarlierMessages
                                        ? "可以继续加载更早的历史。"
                                        : "这段会话可能尚未开始，或只有内部记录。仍可尝试在终端继续会话。"))
                        )
                        .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                    if transcript.hasEarlierMessages {
                        VStack(spacing: 8) {
                            Button(action: loadEarlier) {
                                Label(L10n.string(isLoading ? "正在加载…" : "加载更早的消息"), systemImage: "arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isLoading || !canLoadEarlier)
                            if !canLoadEarlier {
                                Text("已达单次浏览上限。完整记录可通过 Codex 继续查看。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    ForEach(transcript.messages) { message in
                        MessageView(message: message, copy: copy)
                            .frame(maxWidth: 800, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .id(message.id)
                    }
                }
                .listRowInsets(EdgeInsets(top: 14, leading: 28, bottom: 14, trailing: 28))
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .buttonStyle(.borderless)
            .environment(\.defaultMinListRowHeight, 80)
            .onChange(of: transcript.messages.first?.id) { oldFirst, newFirst in
                guard let oldFirst, oldFirst != newFirst, transcript.messages.contains(where: { $0.id == oldFirst })
                else { return }
                proxy.scrollTo(oldFirst, anchor: .top)
            }
        }
    }
}
