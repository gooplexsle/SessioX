import CodexSessionsCore
import Foundation

enum ProjectSearch {
    static func filter(_ projects: [ProjectRecord], query: String) -> [ProjectRecord] {
        guard let normalizedQuery = normalizedQuery(query) else { return projects }
        return projects.filter { project in
            normalized(project.name).contains(normalizedQuery)
                || normalized(project.path).contains(normalizedQuery)
        }
    }

    static func hasQuery(_ query: String) -> Bool {
        normalizedQuery(query) != nil
    }

    private static func normalizedQuery(_ query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return normalized(trimmed)
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}
