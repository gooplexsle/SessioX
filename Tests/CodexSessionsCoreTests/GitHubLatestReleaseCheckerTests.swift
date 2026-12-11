import Foundation
import XCTest

@testable import CodexSessionsCore

final class GitHubLatestReleaseCheckerTests: XCTestCase {
    func testReportsANewerReleaseUsingNumericVersionComparison() async throws {
        let (checker, session) = makeChecker(
            status: 200, payload: releasePayload(tag: "v0.0.10"))
        defer { session.invalidateAndCancel() }

        let result = try await checker.check(currentVersion: "0.0.3")

        XCTAssertEqual(
            result,
            .updateAvailable(
                GitHubLatestRelease(
                    version: "v0.0.10",
                    releaseURL: URL(string: "https://github.com/gooplexsle/SessioX/releases/tag/v0.0.10")!)))
    }

    func testStableReleaseIsNewerThanInstalledPrerelease() async throws {
        let (checker, session) = makeChecker(
            status: 200, payload: releasePayload(tag: "v0.0.3"))
        defer { session.invalidateAndCancel() }

        let result = try await checker.check(currentVersion: "0.0.3-rc.2")

        XCTAssertEqual(
            result,
            .updateAvailable(
                GitHubLatestRelease(
                    version: "v0.0.3",
                    releaseURL: URL(string: "https://github.com/gooplexsle/SessioX/releases/tag/v0.0.3")!)))
    }

    func testEqualOrOlderReleaseReportsNoUpdate() async throws {
        let (checker, session) = makeChecker(
            status: 200, payload: releasePayload(tag: "0.0.3+release.1"))
        defer { session.invalidateAndCancel() }

        let result = try await checker.check(currentVersion: "v0.0.3+build.2")

        XCTAssertEqual(result, .noUpdate(currentVersion: "v0.0.3+build.2", latestReleaseVersion: "0.0.3+release.1"))
    }

    func testGitHubPrereleaseFlagIsReportedAndNotOfferedAsStableUpdate() async throws {
        let (checker, session) = makeChecker(
            status: 200, payload: releasePayload(tag: "v0.0.4", prerelease: true))
        defer { session.invalidateAndCancel() }

        let result = try await checker.check(currentVersion: "0.0.3")

        XCTAssertEqual(result, .prereleaseIgnored(version: "v0.0.4"))
    }

    func testPrereleaseSemanticVersionIsExplicitlyIgnoredEvenWithoutGitHubFlag() async throws {
        let (checker, session) = makeChecker(
            status: 200, payload: releasePayload(tag: "v0.0.4-beta.1"))
        defer { session.invalidateAndCancel() }

        let result = try await checker.check(currentVersion: "0.0.3")

        XCTAssertEqual(result, .prereleaseIgnored(version: "v0.0.4-beta.1"))
    }

    func testNotFoundMeansThereIsNoPublishedRelease() async throws {
        let (checker, session) = makeChecker(status: 404, payload: Data())
        defer { session.invalidateAndCancel() }

        let result = try await checker.check(currentVersion: "0.0.3")
        XCTAssertEqual(result, .noRelease)
    }

    func testRateLimitsHaveADistinctFailure() async {
        for status in [403, 429] {
            let (checker, session) = makeChecker(status: status, payload: Data())
            defer { session.invalidateAndCancel() }

            do {
                _ = try await checker.check(currentVersion: "0.0.3")
                XCTFail("Expected rate limit failure for HTTP \(status)")
            } catch let failure as GitHubReleaseCheckFailure {
                XCTAssertEqual(failure, .rateLimited)
            } catch {
                XCTFail("Unexpected failure: \(error)")
            }
        }
    }

    func testTimeoutIsReportedSeparatelyFromOtherNetworkFailures() async {
        let (checker, session) = makeChecker(failure: URLError(.timedOut))
        defer { session.invalidateAndCancel() }

        do {
            _ = try await checker.check(currentVersion: "0.0.3")
            XCTFail("Expected timeout")
        } catch let failure as GitHubReleaseCheckFailure {
            XCTAssertEqual(failure, .timedOut)
        } catch {
            XCTFail("Unexpected failure: \(error)")
        }
    }

    func testOtherHTTPFailuresPreserveStatusCode() async {
        let (checker, session) = makeChecker(status: 503, payload: Data())
        defer { session.invalidateAndCancel() }

        do {
            _ = try await checker.check(currentVersion: "0.0.3")
            XCTFail("Expected HTTP failure")
        } catch let failure as GitHubReleaseCheckFailure {
            XCTAssertEqual(failure, .httpStatus(503))
        } catch {
            XCTFail("Unexpected failure: \(error)")
        }

    }

    func testMalformedPayloadAndUntrustedReleaseURLAreRejected() async {
        let malformed = makeChecker(status: 200, payload: Data("not JSON".utf8))
        defer { malformed.session.invalidateAndCancel() }
        do {
            _ = try await malformed.checker.check(currentVersion: "0.0.3")
            XCTFail("Expected malformed response failure")
        } catch let failure as GitHubReleaseCheckFailure {
            XCTAssertEqual(failure, .invalidResponse)
        } catch {
            XCTFail("Unexpected failure: \(error)")
        }

        let mismatchedTag = makeChecker(
            status: 200,
            payload: releasePayload(
                tag: "v0.0.4",
                htmlURL: "https://github.com/gooplexsle/SessioX/releases/tag/v0.0.5"))
        defer { mismatchedTag.session.invalidateAndCancel() }
        do {
            _ = try await mismatchedTag.checker.check(currentVersion: "0.0.3")
            XCTFail("Expected release URL tag mismatch failure")
        } catch let failure as GitHubReleaseCheckFailure {
            XCTAssertEqual(failure, .invalidResponse)
        } catch {
            XCTFail("Unexpected failure: \(error)")
        }

        let unsafe = makeChecker(
            status: 200,
            payload: releasePayload(
                tag: "v0.0.4", htmlURL: "https://example.com/releases/tag/v0.0.4"))
        defer { unsafe.session.invalidateAndCancel() }
        do {
            _ = try await unsafe.checker.check(currentVersion: "0.0.3")
            XCTFail("Expected invalid release URL failure")
        } catch let failure as GitHubReleaseCheckFailure {
            XCTAssertEqual(failure, .invalidResponse)
        } catch {
            XCTFail("Unexpected failure: \(error)")
        }
    }

    func testCurrentVersionMustBeComparable() async {
        let (checker, session) = makeChecker(status: 404, payload: Data())
        defer { session.invalidateAndCancel() }

        do {
            _ = try await checker.check(currentVersion: "development")
            XCTFail("Expected unsupported version failure")
        } catch let failure as GitHubReleaseCheckFailure {
            XCTAssertEqual(failure, .unsupportedVersion)
        } catch {
            XCTFail("Unexpected failure: \(error)")
        }
    }

    private func makeChecker(
        status: Int,
        payload: Data
    ) -> (checker: GitHubLatestReleaseChecker, session: URLSession) {
        makeChecker(result: .response(status: status, data: payload))
    }

    private func makeChecker(
        failure: URLError
    ) -> (checker: GitHubLatestReleaseChecker, session: URLSession) {
        makeChecker(result: .failure(failure))
    }

    private func makeChecker(
        result: StubURLProtocol.StubResult
    ) -> (checker: GitHubLatestReleaseChecker, session: URLSession) {
        StubURLProtocol.setResult(result)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let endpoint = URL(string: "https://api.github.com/test/latest")!
        return (GitHubLatestReleaseChecker(session: session, endpoint: endpoint), session)
    }

    private func releasePayload(
        tag: String,
        prerelease: Bool = false,
        draft: Bool = false,
        htmlURL: String? = nil
    ) -> Data {
        let releaseURL = htmlURL ?? "https://github.com/gooplexsle/SessioX/releases/tag/\(tag)"
        let payload: [String: Any] = [
            "tag_name": tag,
            "html_url": releaseURL,
            "draft": draft,
            "prerelease": prerelease,
        ]
        return try! JSONSerialization.data(withJSONObject: payload)
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    enum StubResult {
        case response(status: Int, data: Data)
        case failure(URLError)
    }

    nonisolated(unsafe) private static var configuredResult: StubResult = .response(status: 200, data: Data())
    private static let lock = NSLock()

    static func setResult(_ result: StubResult) {
        lock.lock()
        defer { lock.unlock() }
        configuredResult = result
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let result = Self.configuredResult
        Self.lock.unlock()

        switch result {
        case let .failure(error):
            client?.urlProtocol(self, didFailWithError: error)
        case let .response(status, data):
            guard
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
            else {
                XCTFail("Could not create test HTTP response")
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
