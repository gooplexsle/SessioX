import CodexSessionsCore
import Combine
import Foundation

enum ProjectGitBranchState: Equatable {
    case loading
    case branch(String)
    case detached(String)
    case unavailable
}

@MainActor
final class ProjectGitBranchStore: ObservableObject {
    @Published private(set) var states: [String: ProjectGitBranchState] = [:]

    private let reader: any ProjectGitBranchReading
    private var requests: [String: UUID] = [:]

    init(reader: any ProjectGitBranchReading) {
        self.reader = reader
    }

    func state(for path: String) -> ProjectGitBranchState? {
        states[ProjectPath.canonical(path)]
    }

    func refresh(path: String, forceRefresh: Bool = false) async {
        let canonicalPath = ProjectPath.canonical(path)
        let requestID = UUID()
        requests[canonicalPath] = requestID
        if states[canonicalPath] == nil {
            states[canonicalPath] = .loading
        }

        let result = await reader.branch(for: canonicalPath, forceRefresh: forceRefresh)
        guard requests[canonicalPath] == requestID else { return }
        requests[canonicalPath] = nil

        guard !Task.isCancelled else {
            if states[canonicalPath] == .loading {
                states[canonicalPath] = nil
            }
            return
        }

        switch result {
        case let .branch(name): states[canonicalPath] = .branch(name)
        case let .detached(hash): states[canonicalPath] = .detached(hash)
        case nil: states[canonicalPath] = .unavailable
        }
    }
}
