import Foundation

public enum TerminalApplication: String, Codable, CaseIterable, Identifiable, Sendable {
    case ghostty, terminal, iterm2
    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .ghostty: return "Ghostty"
        case .terminal: return "Terminal"
        case .iterm2: return "iTerm2"
        }
    }
    public var bundleIdentifier: String {
        switch self {
        case .ghostty: return "com.mitchellh.ghostty"
        case .terminal: return "com.apple.Terminal"
        case .iterm2: return "com.googlecode.iterm2"
        }
    }
}

public struct AppPreferences: Codable, Sendable {
    public var favoriteProjects: Set<String> = []
    public var favoriteProjectsByAgent: [String: Set<String>] = [:]
    public var favoriteSessions: Set<String> = []
    public var favoriteSessionsByAgent: [String: Set<String>] = [:]
    public var removedProjects: Set<String> = []
    public var knownProjects: Set<String> = []
    public var codexHomePath: String = ""
    public var codexExecutablePath: String = ""
    public var showSubagents = false
    public var appearance = "system"
    public var language: AppLanguage = .system
    public var terminal: TerminalApplication = .ghostty
    public var selectedProject: String?
    public var selectedSessionID: String?
    public var selectedSessionIDsByAgent: [String: String] = [:]
    public var selectedAgent: AgentID = .codex
    public var scope = "all"
    public init() {}

    enum CodingKeys: String, CodingKey {
        case favoriteProjects, favoriteProjectsByAgent, favoriteSessions, favoriteSessionsByAgent
        case removedProjects, knownProjects
        case codexHomePath, codexExecutablePath
        case showSubagents, appearance, language, terminal, selectedProject, selectedSessionID
        case selectedSessionIDsByAgent, selectedAgent, scope
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        favoriteProjects = try values.decodeIfPresent(Set<String>.self, forKey: .favoriteProjects) ?? []
        favoriteProjectsByAgent =
            try values.decodeIfPresent(
                [String: Set<String>].self, forKey: .favoriteProjectsByAgent) ?? [:]
        favoriteSessions = try values.decodeIfPresent(Set<String>.self, forKey: .favoriteSessions) ?? []
        favoriteSessionsByAgent =
            try values.decodeIfPresent(
                [String: Set<String>].self, forKey: .favoriteSessionsByAgent) ?? [:]
        removedProjects = try values.decodeIfPresent(Set<String>.self, forKey: .removedProjects) ?? []
        knownProjects = try values.decodeIfPresent(Set<String>.self, forKey: .knownProjects) ?? []
        codexHomePath = try values.decodeIfPresent(String.self, forKey: .codexHomePath) ?? ""
        codexExecutablePath = try values.decodeIfPresent(String.self, forKey: .codexExecutablePath) ?? ""
        showSubagents = try values.decodeIfPresent(Bool.self, forKey: .showSubagents) ?? false
        appearance = try values.decodeIfPresent(String.self, forKey: .appearance) ?? "system"
        language = try values.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        terminal = try values.decodeIfPresent(TerminalApplication.self, forKey: .terminal) ?? .ghostty
        selectedProject = try values.decodeIfPresent(String.self, forKey: .selectedProject)
        selectedSessionID = try values.decodeIfPresent(String.self, forKey: .selectedSessionID)
        selectedSessionIDsByAgent =
            try values.decodeIfPresent(
                [String: String].self, forKey: .selectedSessionIDsByAgent) ?? [:]
        selectedAgent = try values.decodeIfPresent(AgentID.self, forKey: .selectedAgent) ?? .codex
        if selectedSessionIDsByAgent[AgentID.codex.rawValue] == nil, let selectedSessionID {
            selectedSessionIDsByAgent[AgentID.codex.rawValue] = selectedSessionID
        }
        scope = try values.decodeIfPresent(String.self, forKey: .scope) ?? "all"
    }

    public func favoriteSessionIDs(for agent: AgentID) -> Set<String> {
        if agent == .codex { return favoriteSessions.union(favoriteSessionsByAgent[agent.rawValue] ?? []) }
        return favoriteSessionsByAgent[agent.rawValue] ?? []
    }

    public func favoriteProjectPaths(for agent: AgentID) -> Set<String> {
        let agentProjects = favoriteProjectsByAgent[agent.rawValue] ?? []
        if agent == .codex { return favoriteProjects.union(agentProjects) }
        return agentProjects
    }

    public mutating func setFavoriteProjectPaths(_ paths: Set<String>, for agent: AgentID) {
        if agent == .codex {
            favoriteProjects = paths
            favoriteProjectsByAgent.removeValue(forKey: agent.rawValue)
        } else {
            favoriteProjectsByAgent[agent.rawValue] = paths
        }
    }

    public mutating func setFavoriteSessionIDs(_ identifiers: Set<String>, for agent: AgentID) {
        if agent == .codex {
            favoriteSessions = identifiers
            favoriteSessionsByAgent.removeValue(forKey: agent.rawValue)
        } else {
            favoriteSessionsByAgent[agent.rawValue] = identifiers
        }
    }

    public func selectedSessionID(for agent: AgentID) -> String? {
        selectedSessionIDsByAgent[agent.rawValue] ?? (agent == .codex ? selectedSessionID : nil)
    }

    public mutating func setSelectedSessionID(_ identifier: String?, for agent: AgentID) {
        selectedSessionIDsByAgent[agent.rawValue] = identifier
        if agent == .codex { selectedSessionID = identifier }
    }
}

public struct PreferencesFile {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> AppPreferences {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppPreferences() }
        return try JSONDecoder().decode(AppPreferences.self, from: Data(contentsOf: url))
    }

    public func save(_ preferences: AppPreferences) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(preferences).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
