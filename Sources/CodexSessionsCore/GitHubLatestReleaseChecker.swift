import Foundation

public struct GitHubLatestRelease: Equatable, Sendable {
    public let version: String
    public let releaseURL: URL

    public init(version: String, releaseURL: URL) {
        self.version = version
        self.releaseURL = releaseURL
    }
}

public enum GitHubReleaseCheckResult: Equatable, Sendable {
    case updateAvailable(GitHubLatestRelease)
    case noUpdate(currentVersion: String, latestReleaseVersion: String)
    case noRelease
    case prereleaseIgnored(version: String)
}

public enum GitHubReleaseCheckFailure: Error, Equatable, Sendable {
    case timedOut
    case rateLimited
    case httpStatus(Int)
    case networkFailure
    case invalidResponse
    case unsupportedVersion
}

/// Checks the public GitHub latest-release endpoint. It only reports an update;
/// downloading and installing releases remains a user action.
public actor GitHubLatestReleaseChecker {
    public static let defaultEndpoint = URL(
        string: "https://api.github.com/repos/gooplexsle/SessioX/releases/latest")!

    private let session: URLSession
    private let endpoint: URL

    public init(session: URLSession = .shared, endpoint: URL? = nil) {
        self.session = session
        self.endpoint = endpoint ?? Self.defaultEndpoint
    }

    public func check(currentVersion: String) async throws -> GitHubReleaseCheckResult {
        guard let current = SemanticVersion(currentVersion) else {
            throw GitHubReleaseCheckFailure.unsupportedVersion
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("SessioX Update Check", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw GitHubReleaseCheckFailure.timedOut
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw GitHubReleaseCheckFailure.networkFailure
        }

        guard let http = response as? HTTPURLResponse else {
            throw GitHubReleaseCheckFailure.invalidResponse
        }
        if http.statusCode == 404 { return .noRelease }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw GitHubReleaseCheckFailure.rateLimited
        }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubReleaseCheckFailure.httpStatus(http.statusCode)
        }

        let payload: ReleasePayload
        do {
            payload = try JSONDecoder().decode(ReleasePayload.self, from: data)
        } catch {
            throw GitHubReleaseCheckFailure.invalidResponse
        }
        guard !payload.tagName.isEmpty,
            let releaseVersion = SemanticVersion(payload.tagName),
            let releaseURL = Self.validatedReleaseURL(payload.htmlURL, tagName: payload.tagName)
        else {
            throw GitHubReleaseCheckFailure.invalidResponse
        }

        if payload.draft { return .noRelease }
        if payload.prerelease || releaseVersion.isPrerelease {
            return .prereleaseIgnored(version: payload.tagName)
        }

        if releaseVersion > current {
            return .updateAvailable(
                GitHubLatestRelease(version: payload.tagName, releaseURL: releaseURL))
        }
        return .noUpdate(currentVersion: currentVersion, latestReleaseVersion: payload.tagName)
    }

    private static func validatedReleaseURL(_ rawValue: String, tagName: String) -> URL? {
        guard let url = URL(string: rawValue),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "https",
            components.host?.lowercased() == "github.com",
            components.user == nil,
            components.password == nil,
            components.query == nil,
            components.fragment == nil,
            components.path == "/gooplexsle/SessioX/releases/tag/\(tagName)"
        else {
            return nil
        }
        return url
    }
}

private struct ReleasePayload: Decodable {
    let tagName: String
    let htmlURL: String
    let draft: Bool
    let prerelease: Bool

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case draft
        case prerelease
    }
}

private struct SemanticVersion: Comparable {
    private let components: [String]
    private let prereleaseIdentifiers: [String]?

    var isPrerelease: Bool { prereleaseIdentifiers != nil }

    init?(_ value: String) {
        var value = value
        if value.first == "v" || value.first == "V" { value.removeFirst() }
        guard !value.isEmpty else { return nil }

        let buildParts = value.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        guard buildParts.count == 1 || Self.isValidBuildMetadata(String(buildParts[1])) else { return nil }
        let versionAndPrerelease = String(buildParts[0])
        let prereleaseParts = versionAndPrerelease.split(
            separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = String(prereleaseParts[0])
        let components = core.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard components.count == 3, components.allSatisfy(Self.isCanonicalNumericIdentifier) else { return nil }

        let prerelease: [String]?
        if prereleaseParts.count == 2 {
            let rawIdentifiers = String(prereleaseParts[1])
            let identifiers = rawIdentifiers.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !identifiers.isEmpty,
                identifiers.allSatisfy(Self.isValidPrereleaseIdentifier)
            else { return nil }
            prerelease = identifiers
        } else {
            prerelease = nil
        }

        self.components = components
        self.prereleaseIdentifiers = prerelease
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for (left, right) in zip(lhs.components, rhs.components) where left != right {
            return numericIdentifier(left, isLessThan: right)
        }

        switch (lhs.prereleaseIdentifiers, rhs.prereleaseIdentifiers) {
        case (nil, nil): return false
        case (nil, .some): return false
        case (.some, nil): return true
        case let (.some(left), .some(right)):
            for (leftIdentifier, rightIdentifier) in zip(left, right) where leftIdentifier != rightIdentifier {
                return prereleaseIdentifier(leftIdentifier, isLessThan: rightIdentifier)
            }
            return left.count < right.count
        }
    }

    private static func isCanonicalNumericIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
            && (value == "0" || value.first != "0")
    }

    private static func isValidPrereleaseIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty,
            value.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
            })
        else { return false }
        let isNumeric = value.utf8.allSatisfy { (48...57).contains($0) }
        return !isNumeric || value == "0" || value.first != "0"
    }

    private static func isValidBuildMetadata(_ value: String) -> Bool {
        !value.isEmpty
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { identifier in
                !identifier.isEmpty
                    && identifier.utf8.allSatisfy {
                        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
                    }
            }
    }

    private static func numericIdentifier(_ lhs: String, isLessThan rhs: String) -> Bool {
        if lhs.count != rhs.count { return lhs.count < rhs.count }
        return lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
    }

    private static func prereleaseIdentifier(_ lhs: String, isLessThan rhs: String) -> Bool {
        let lhsNumeric = lhs.utf8.allSatisfy { (48...57).contains($0) }
        let rhsNumeric = rhs.utf8.allSatisfy { (48...57).contains($0) }
        switch (lhsNumeric, rhsNumeric) {
        case (true, true): return numericIdentifier(lhs, isLessThan: rhs)
        case (true, false): return true
        case (false, true): return false
        case (false, false): return lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
        }
    }
}
