import Foundation

public enum AgentID: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case codex
    case claudeCode
    case openCode

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claudeCode: return "Claude Code"
        case .openCode: return "OpenCode"
        }
    }
}

public struct AgentCapabilities: OptionSet, Hashable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let readSessions = Self(rawValue: 1 << 0)
    public static let viewTranscript = Self(rawValue: 1 << 1)
    public static let resume = Self(rawValue: 1 << 2)
    public static let archive = Self(rawValue: 1 << 3)
    public static let delete = Self(rawValue: 1 << 4)
    public static let toolMessages = Self(rawValue: 1 << 5)
    public static let createSession = Self(rawValue: 1 << 6)
}

public struct AgentDescriptor: Hashable, Sendable {
    public let id: AgentID
    public let displayName: String
    public let symbol: String
    public let capabilities: AgentCapabilities

    public init(id: AgentID, displayName: String, symbol: String, capabilities: AgentCapabilities) {
        self.id = id
        self.displayName = displayName
        self.symbol = symbol
        self.capabilities = capabilities
    }
}

public struct AgentResumeCommand: Hashable, Sendable {
    public let executable: String
    public let arguments: [String]
    public let workingDirectory: String
    public let environment: [String: String]

    public init(
        executable: String, arguments: [String], workingDirectory: String,
        environment: [String: String] = [:]
    ) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
    }

    public var shellCommand: String {
        let environmentAssignments = environment.keys.sorted().map { key in
            "\(key)=\(TerminalCommand.quote(environment[key] ?? ""))"
        }.joined(separator: " ")
        let environmentPrefix = environmentAssignments.isEmpty ? "" : "env \(environmentAssignments) "
        let command = ([executable] + arguments).map(TerminalCommand.quote).joined(separator: " ")
        return "cd -- \(TerminalCommand.quote(workingDirectory)) && \(environmentPrefix)\(command)"
    }
}

public protocol AgentSessionProvider: Sendable {
    var descriptor: AgentDescriptor { get }

    func loadSessions(showSubagents: Bool) async throws -> SessionSnapshot
    func loadTranscript(for session: SessionRecord, includeTools: Bool, limit: Int) async throws -> Transcript
    func resumeCommand(for session: SessionRecord) -> AgentResumeCommand?
    func archiveSession(_ session: SessionRecord) async throws
    func unarchiveSession(_ session: SessionRecord) async throws
    func deleteSession(_ session: SessionRecord) async throws
}

/// A provider that can safely move a session's validated assets to Trash after
/// the user explicitly confirms that unrecognized associated data is included.
public protocol ForceDeletingAgentSessionProvider: AgentSessionProvider {
    func forceDeleteSession(_ session: SessionRecord) async throws
}

public extension AgentSessionProvider {
    func archiveSession(_ session: SessionRecord) async throws {
        _ = session
        throw AgentSessionFailure(message: "该 Agent 不支持归档会话。")
    }

    func unarchiveSession(_ session: SessionRecord) async throws {
        _ = session
        throw AgentSessionFailure(message: "该 Agent 不支持取消归档。")
    }

    func deleteSession(_ session: SessionRecord) async throws {
        _ = session
        throw AgentSessionFailure(message: "该 Agent 不支持删除会话。")
    }
}

public enum AgentProviderRegistryError: LocalizedError, Equatable, Sendable {
    case duplicateProvider(AgentID)

    public var errorDescription: String? {
        switch self {
        case .duplicateProvider(let id): return "\(id.displayName) provider was registered more than once."
        }
    }
}

/// Stores the available providers and resolves them by the stable agent identifier.
public struct AgentProviderRegistry: Sendable {
    private let providers: [AgentID: any AgentSessionProvider]

    public init(providers: [any AgentSessionProvider]) throws {
        var indexed: [AgentID: any AgentSessionProvider] = [:]
        for provider in providers {
            let id = provider.descriptor.id
            guard indexed[id] == nil else { throw AgentProviderRegistryError.duplicateProvider(id) }
            indexed[id] = provider
        }
        self.providers = indexed
    }

    public var descriptors: [AgentDescriptor] {
        providers.values.map(\.descriptor).sorted { $0.id.rawValue < $1.id.rawValue }
    }

    public func provider(for id: AgentID) -> (any AgentSessionProvider)? { providers[id] }
}

public struct AgentSessionFailure: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) { self.message = message }
}
