import Foundation

public enum JSONValue: Codable, Equatable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            self = .array(try container.decode([JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public subscript(_ key: String) -> JSONValue {
        guard case .object(let values) = self else { return .null }
        return values[key] ?? .null
    }
    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }
    public var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
    public var array: [JSONValue] {
        if case .array(let value) = self { return value }
        return []
    }
    public var object: [String: JSONValue] {
        if case .object(let value) = self { return value }
        return [:]
    }
    public var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}

public struct AppServerNotification: Sendable {
    public let method: String
    public let params: JSONValue
    public init(method: String, params: JSONValue) {
        self.method = method
        self.params = params
    }
}

public struct AppServerFailure: LocalizedError, Sendable {
    public let code: Int?
    public let message: String
    public var errorDescription: String? { message }
    public init(code: Int? = nil, message: String) {
        self.code = code
        self.message = message
    }
}

public protocol AppServerRequesting: Sendable {
    func request(method: String, params: JSONValue) async throws -> JSONValue
}

struct JSONRPCFramer {
    private var buffer = Data()
    mutating func append(_ data: Data) throws -> [JSONValue] {
        buffer.append(data)
        var messages: [JSONValue] = []
        while let newline = buffer.firstIndex(of: 10) {
            let line = buffer[..<newline]
            if line.count > 64 * 1024 * 1024 {
                throw AppServerFailure(message: "Codex App Server 返回的消息超出接收上限。")
            }
            if !line.isEmpty { messages.append(try JSONDecoder().decode(JSONValue.self, from: line)) }
            buffer.removeSubrange(...newline)
        }
        if buffer.count > 64 * 1024 * 1024 {
            throw AppServerFailure(message: "Codex App Server 返回的消息超出接收上限。")
        }
        return messages
    }
}
