import CodexSessionsCore
import Foundation

enum DemoData {
    private static let base = "/Users/demo/Projects"
    static let sessions: [SessionRecord] = {
        let entries: [(String, String, String, Int, String)] = [
            ("atlas", "为项目添加深色模式", "让主题跟随系统，并保存用户的偏好设置。", 8, "feat/dark-mode"),
            ("atlas", "梳理组件库的目录结构", "按功能组织组件，统一导出方式。", 42, "main"),
            ("atlas", "修复搜索结果的分页问题", "翻到第二页时，筛选条件没有被保留。", 160, "fix/search"),
            ("atlas", "实现工作区切换", "支持在多个工作区之间快速切换。", 1400, "main"),
            ("atlas", "优化首屏加载速度", "分析不必要的请求和组件渲染。", 2800, "perf/startup"),
            ("小记", "设计 Markdown 编辑器", "增加预览、代码高亮和快捷键。", 70, "main"),
            ("小记", "整理本地文件存储", "按文件夹管理笔记，支持移动和重命名。", 3100, "main"),
            ("studio-api", "补充身份认证测试", "覆盖令牌过期和刷新失败的情况。", 210, "test/auth"),
            ("studio-api", "审查数据库迁移", "检查索引和回滚路径。", 4500, "main"),
            ("personal-site", "更新作品集页面", "让项目图片和介绍在小窗口下也清晰可读。", 6200, "main"),
        ]
        return entries.enumerated().map { index, entry in
            SessionRecord(
                id: String(format: "00000000-0000-4000-8000-%012d", index + 1),
                projectPath: base + "/" + entry.0, title: entry.1, preview: entry.2,
                createdAt: Date().addingTimeInterval(-Double(entry.3 + 80) * 60),
                updatedAt: Date().addingTimeInterval(-Double(entry.3) * 60),
                model: "gpt-5.4", branch: entry.4, source: "cli", isArchived: index == 8)
        }
    }()

    static func messages(for session: SessionRecord) -> [SessionMessage] {
        [
            SessionMessage(id: "demo-1", role: .user, text: session.preview, timestamp: session.createdAt),
            SessionMessage(
                id: "demo-2", role: .assistant,
                text: "我会先检查现有的主题结构和设置入口，让新功能沿用项目已有的组件。\n\n主要涉及三个部分：\n\n- 系统外观与用户选择的优先级\n- 主题切换时的即时更新\n- 重新打开应用后的偏好恢复",
                timestamp: session.createdAt.addingTimeInterval(30)),
            SessionMessage(
                id: "demo-3", role: .user, text: "可以，默认跟随系统。也保留手动切换的选项。",
                timestamp: session.createdAt.addingTimeInterval(180)),
            SessionMessage(
                id: "demo-4", role: .assistant,
                text:
                    "已加入三种外观选项：**跟随系统、浅色、深色**。选择后立即生效，并会在下次打开时恢复。\n\n```swift\nenum Appearance: String, CaseIterable {\n    case system\n    case light\n    case dark\n}\n```\n\n设置入口使用原生选择器，主题颜色统一从语义色读取。已验证系统外观切换和偏好保存。\n\n接下来可以继续调整深色模式下的代码块和分隔线。",
                timestamp: session.updatedAt),
        ]
    }
}
