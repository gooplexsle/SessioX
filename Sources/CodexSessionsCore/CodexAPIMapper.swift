import Foundation

public enum CodexAPIMapper {
    public static func status(_ value: JSONValue) -> SessionRuntimeStatus {
        switch value["type"].string {
        case "notLoaded": return .notLoaded
        case "idle": return .idle
        case "active":
            let flags = value["activeFlags"].array.compactMap(\.string)
            if flags.contains("waitingOnApproval") { return .waitingOnApproval }
            if flags.contains("waitingOnUserInput") { return .waitingOnUserInput }
            return .active
        case "systemError": return .systemError
        default: return .unknown
        }
    }

    public static func thread(_ value: JSONValue, archived: Bool) throws -> SessionRecord {
        guard let id = value["id"].string, !id.isEmpty, let cwd = value["cwd"].string, cwd.hasPrefix("/"),
            let created = value["createdAt"].number, let updated = value["updatedAt"].number
        else {
            throw AppServerFailure(message: "Codex API 返回的会话缺少必要字段，请检查 CLI 版本。")
        }
        let preview = value["preview"].string ?? ""
        let name = value["name"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = value["source"].string ?? (value["source"]["subAgent"] != .null ? "subAgent" : "unknown")
        return SessionRecord(
            id: id, projectPath: cwd, title: name.isEmpty ? String(preview.prefix(100)) : name,
            preview: preview, createdAt: Date(timeIntervalSince1970: created),
            updatedAt: Date(timeIntervalSince1970: updated), model: value["model"].string ?? "",
            branch: value["gitInfo"]["branch"].string ?? "", source: source,
            runtimeStatus: status(value["status"]), historyMode: value["historyMode"].string ?? "legacy",
            isArchived: archived, isSubagent: source == "subAgent" || value["parentThreadId"].string != nil)
    }

    public static func message(_ item: JSONValue, timestamp: Date?, includeTools: Bool) -> SessionMessage? {
        guard let kind = item["type"].string, let id = item["id"].string else { return nil }
        switch kind {
        case "userMessage":
            let text = item["content"].array.compactMap { content -> String? in
                if let text = content["text"].string { return text }
                switch content["type"].string {
                case "image", "localImage": return "[图片附件]"
                case "audio": return "[音频附件]"
                default: return nil
                }
            }.joined(separator: "\n")
            guard hasDisplayableText(text) else { return nil }
            return SessionMessage(id: id, role: .user, text: text, timestamp: timestamp)
        case "agentMessage":
            guard let text = item["text"].string, hasDisplayableText(text) else { return nil }
            return SessionMessage(
                id: id, role: .assistant, text: text, timestamp: timestamp, kind: item["phase"].string ?? "")
        default:
            guard includeTools else { return nil }
            let text: String
            switch kind {
            case "commandExecution":
                text = [item["command"].string, item["aggregatedOutput"].string.map { String($0.prefix(12_000)) }]
                    .compactMap { $0 }.joined(separator: "\n\n")
            case "mcpToolCall":
                text = [item["server"].string, item["tool"].string].compactMap { $0 }.joined(separator: " / ")
            case "fileChange": text = item["changes"].array.compactMap { $0["path"].string }.joined(separator: "\n")
            case "webSearch": text = item["query"].string ?? "网页搜索"
            case "imageGeneration": text = "生成图片"
            default: return nil
            }
            return SessionMessage(
                id: id, role: .tool, text: text.isEmpty ? kind : text, timestamp: timestamp, kind: kind)
        }
    }

    private static func hasDisplayableText(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint
                && $0.properties.generalCategory != .control
        }
    }
}
