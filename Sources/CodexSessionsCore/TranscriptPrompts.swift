public extension Transcript {
    var userPromptText: String? {
        let prompts = messages.lazy
            .filter { $0.role == .user }
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.text)
        let result = prompts.joined(separator: "\n\n")
        return result.isEmpty ? nil : result
    }
}
