import AppKit
import CodexSessionsCore
import SwiftUI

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

struct DeletionProgressView: View {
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
