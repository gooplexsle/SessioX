import Foundation
import XCTest

@testable import CodexSessionsCore

final class OfficialAPIIntegrationTests: XCTestCase {
    func testInstalledCodexReadOnlyHistoryAPIs() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["CODEX_SESSIONS_INTEGRATION"] == "1" else {
            throw XCTSkip("Set CODEX_SESSIONS_INTEGRATION=1 to verify the installed official CLI")
        }
        let executable = environment["CODEX_SESSIONS_EXECUTABLE"] ?? "/opt/homebrew/bin/codex"
        let home =
            environment["CODEX_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path
        let client = AppServerClient(executable: URL(fileURLWithPath: executable), home: URL(fileURLWithPath: home))
        do {
            let repository = SessionRepository(client: client)
            let snapshot = try await repository.loadSessions()
            XCTAssertEqual(snapshot.source, "Codex App Server API")
            if let session = snapshot.sessions.first {
                let transcript = try await repository.loadTranscript(for: session, limit: 10)
                XCTAssertLessThanOrEqual(transcript.messages.count, 10)
            }
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
    }
}
