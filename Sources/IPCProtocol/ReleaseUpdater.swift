import CryptoKit
import Foundation

public enum ReleaseConstants {
    public static let canonicalRepo = "eatingDream/mac-discharge"
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/eatingDream/mac-discharge/releases/latest")!
    public static let allowedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]
    public static let maxMetadataBytes: Int = 1 * 1024 * 1024
    public static let maxChecksumBytes: Int = 4 * 1024
    public static let maxArchiveBytes: Int = 50 * 1024 * 1024
    public static let autoCheckThrottleSeconds: TimeInterval = 12 * 60 * 60
}

public struct ReleaseVersion: Comparable, Equatable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public var tagName: String { "v\(major).\(minor).\(patch)" }
    public var bareString: String { "\(major).\(minor).\(patch)" }
    public var description: String { tagName }

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Strict SemVer tag parser matching `^v([0-9]+)\.([0-9]+)\.([0-9]+)$`.
    public static func parseTag(_ raw: String) -> ReleaseVersion? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("v") else { return nil }
        return parseComponents(String(trimmed.dropFirst()))
    }

    /// Parses bare `X.Y.Z` or `vX.Y.Z` (used for `BuildVersion.version`).
    public static func parseFlexible(_ raw: String) -> ReleaseVersion? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        return parseComponents(body)
    }

    private static func parseComponents(_ body: String) -> ReleaseVersion? {
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(3)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
            guard let val = Int(part) else { return nil }
            nums.append(val)
        }
        return ReleaseVersion(major: nums[0], minor: nums[1], patch: nums[2])
    }

    public static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct ReleaseInfo: Equatable, Codable {
    public let tagName: String
    public let version: ReleaseVersion
    public let htmlURL: URL
    public let archiveName: String
    public let archiveURL: URL
    public let archiveSizeBytes: Int?
    public let checksumName: String
    public let checksumURL: URL
    public let expectedSHA256: String
    public let publishedAtISO: String?

    public init(
        tagName: String,
        version: ReleaseVersion,
        htmlURL: URL,
        archiveName: String,
        archiveURL: URL,
        archiveSizeBytes: Int?,
        checksumName: String,
        checksumURL: URL,
        expectedSHA256: String,
        publishedAtISO: String?
    ) {
        self.tagName = tagName
        self.version = version
        self.htmlURL = htmlURL
        self.archiveName = archiveName
        self.archiveURL = archiveURL
        self.archiveSizeBytes = archiveSizeBytes
        self.checksumName = checksumName
        self.checksumURL = checksumURL
        self.expectedSHA256 = expectedSHA256
        self.publishedAtISO = publishedAtISO
    }
}

public enum ReleaseCheckResult: Equatable {
    case upToDate(currentVersion: String, remoteVersion: String?)
    case noPublishedRelease(currentVersion: String)
    case updateAvailable(ReleaseInfo)
}

public struct StagedRelease: Equatable {
    public let stagingDirURL: URL
    public let archiveURL: URL
    public let expectedSHA256: String
    public let release: ReleaseInfo

    public init(stagingDirURL: URL, archiveURL: URL, expectedSHA256: String, release: ReleaseInfo) {
        self.stagingDirURL = stagingDirURL
        self.archiveURL = archiveURL
        self.expectedSHA256 = expectedSHA256
        self.release = release
    }

    public func cleanup() {
        try? FileManager.default.removeItem(at: stagingDirURL)
    }
}

public enum ReleaseUpdaterError: Error, Equatable {
    case untrustedRemoteURL(String)
    case rateLimited(statusCode: Int)
    case httpError(statusCode: Int)
    case transportFailed(String)
    case invalidResponse(String)
    case missingAssets(tag: String)
    case assetTooLarge(name: String, sizeBytes: Int, maxBytes: Int)
    case checksumMismatch(expected: String, actual: String)
    case unsafeArchive(String)
    case privilegeCanceled
    case upgradeFailed(String)

    public func localizedMessage(lang: IPCLanguage) -> String {
        switch self {
        case .untrustedRemoteURL(let url):
            return lang == .zh
                ? "已拒绝不受信任的更新地址（仅允许 GitHub HTTPS 域名）: \(url)"
                : "Rejected untrusted update URL (only pinned GitHub HTTPS hosts are allowed): \(url)"
        case .rateLimited(let code):
            return lang == .zh
                ? "GitHub API 请求受限（HTTP \(code)），请稍后再试"
                : "GitHub API rate limit reached (HTTP \(code)); please try again later."
        case .httpError(let code):
            return lang == .zh
                ? "检查或下载更新失败（HTTP \(code)）"
                : "Update request failed with HTTP status \(code)."
        case .transportFailed(let detail):
            return lang == .zh
                ? "网络请求失败：\(detail)"
                : "Network request failed: \(detail)"
        case .invalidResponse(let detail):
            return lang == .zh
                ? "GitHub Release 元数据无效：\(detail)"
                : "Invalid GitHub Release metadata: \(detail)"
        case .missingAssets(let tag):
            return lang == .zh
                ? "版本 \(tag) 缺少 arm64 安装包或 SHA-256 校验文件"
                : "Release \(tag) is missing required arm64 archive or SHA-256 checksum assets."
        case .assetTooLarge(let name, let sizeBytes, let maxBytes):
            return lang == .zh
                ? "发布文件 \(name) 体积超限（\(sizeBytes) > \(maxBytes) 字节）"
                : "Release asset '\(name)' exceeds size limit (\(sizeBytes) > \(maxBytes) bytes)."
        case .checksumMismatch(let expected, let actual):
            return lang == .zh
                ? "安装包 SHA-256 校验失败（期望 \(expected.prefix(12))，实际 \(actual.prefix(12))）"
                : "Archive SHA-256 mismatch (expected \(expected.prefix(12)), got \(actual.prefix(12)))."
        case .unsafeArchive(let detail):
            return lang == .zh
                ? "安装包安全检查未通过：\(detail)"
                : "Archive failed safety validation: \(detail)"
        case .privilegeCanceled:
            return lang == .zh
                ? "已取消管理员授权"
                : "Administrator authorization canceled."
        case .upgradeFailed(let detail):
            return lang == .zh
                ? "安装升级失败：\(detail)"
                : "Upgrade installation failed: \(detail)"
        }
    }
}

public protocol ReleaseTransport {
    func fetchData(from url: URL, headers: [String: String], maxBytes: Int) throws -> (data: Data, statusCode: Int)
    func downloadFile(from url: URL, to destinationURL: URL, maxBytes: Int) throws -> Int
}

public final class PinnedRedirectSessionDelegate: NSObject, URLSessionTaskDelegate {
    public private(set) var rejectedRedirectURL: URL?

    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url else {
            rejectedRedirectURL = URL(string: "about:invalid")
            completionHandler(nil)
            return
        }
        do {
            try ReleaseUpdater.validateRemoteURL(nextURL)
            completionHandler(request)
        } catch {
            rejectedRedirectURL = nextURL
            completionHandler(nil)
        }
    }
}

public final class URLSessionReleaseTransport: ReleaseTransport {
    public init() {}

    private func makeSession(delegate: PinnedRedirectSessionDelegate) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 90
        return URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    public func fetchData(from url: URL, headers: [String: String], maxBytes: Int) throws -> (data: Data, statusCode: Int) {
        try ReleaseUpdater.validateRemoteURL(url)
        let delegate = PinnedRedirectSessionDelegate()
        let session = makeSession(delegate: delegate)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.timeoutInterval = 15
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }

        let sem = DispatchSemaphore(value: 0)
        var outData: Data?
        var outResp: URLResponse?
        var outErr: Error?

        let task = session.dataTask(with: req) { data, response, error in
            outData = data
            outResp = response
            outErr = error
            sem.signal()
        }
        task.resume()
        sem.wait()

        if let rejected = delegate.rejectedRedirectURL {
            throw ReleaseUpdaterError.untrustedRemoteURL(rejected.absoluteString)
        }
        if let err = outErr {
            throw ReleaseUpdaterError.transportFailed(err.localizedDescription)
        }
        guard let http = outResp as? HTTPURLResponse else {
            throw ReleaseUpdaterError.invalidResponse("missing HTTP response")
        }
        if let finalURL = http.url {
            try ReleaseUpdater.validateRemoteURL(finalURL)
        }
        if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
            throw ReleaseUpdaterError.assetTooLarge(
                name: url.lastPathComponent,
                sizeBytes: Int(http.expectedContentLength),
                maxBytes: maxBytes
            )
        }
        let data = outData ?? Data()
        if data.count > maxBytes {
            throw ReleaseUpdaterError.assetTooLarge(
                name: url.lastPathComponent,
                sizeBytes: data.count,
                maxBytes: maxBytes
            )
        }
        return (data, http.statusCode)
    }

    public func downloadFile(from url: URL, to destinationURL: URL, maxBytes: Int) throws -> Int {
        try ReleaseUpdater.validateRemoteURL(url)
        let delegate = PinnedRedirectSessionDelegate()
        let session = makeSession(delegate: delegate)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.timeoutInterval = 90
        req.setValue("MacDischarge/\(BuildVersion.version)", forHTTPHeaderField: "User-Agent")

        let sem = DispatchSemaphore(value: 0)
        var outTempURL: URL?
        var outResp: URLResponse?
        var outErr: Error?

        let task = session.downloadTask(with: req) { tempURL, response, error in
            if let tempURL = tempURL {
                let stagedTemp = destinationURL.deletingLastPathComponent()
                    .appendingPathComponent(".download.\(UUID().uuidString)")
                do {
                    try? FileManager.default.removeItem(at: stagedTemp)
                    try FileManager.default.moveItem(at: tempURL, to: stagedTemp)
                    outTempURL = stagedTemp
                } catch {
                    outErr = error
                }
            }
            outResp = response
            if outErr == nil {
                outErr = error
            }
            sem.signal()
        }
        task.resume()
        sem.wait()

        defer {
            if let temp = outTempURL {
                try? FileManager.default.removeItem(at: temp)
            }
        }

        if let rejected = delegate.rejectedRedirectURL {
            throw ReleaseUpdaterError.untrustedRemoteURL(rejected.absoluteString)
        }
        if let err = outErr {
            throw ReleaseUpdaterError.transportFailed(err.localizedDescription)
        }
        guard let http = outResp as? HTTPURLResponse else {
            throw ReleaseUpdaterError.invalidResponse("missing HTTP response")
        }
        if let finalURL = http.url {
            try ReleaseUpdater.validateRemoteURL(finalURL)
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw ReleaseUpdaterError.rateLimited(statusCode: http.statusCode)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ReleaseUpdaterError.httpError(statusCode: http.statusCode)
        }
        guard let downloadedURL = outTempURL else {
            throw ReleaseUpdaterError.transportFailed("download finished without temporary file")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: downloadedURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        if size <= 0 {
            throw ReleaseUpdaterError.invalidResponse("downloaded archive is empty")
        }
        if size > maxBytes {
            throw ReleaseUpdaterError.assetTooLarge(
                name: destinationURL.lastPathComponent,
                sizeBytes: size,
                maxBytes: maxBytes
            )
        }
        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: downloadedURL, to: destinationURL)
        outTempURL = nil
        return http.statusCode
    }
}

private struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        let size: Int?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
        }
    }

    let tagName: String
    let draft: Bool?
    let prerelease: Bool?
    let htmlURL: String?
    let publishedAt: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft
        case prerelease
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }
}

public enum ReleaseUpdater {
    public static func validateRemoteURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https",
              url.user == nil,
              url.password == nil,
              (url.port == nil || url.port == 443),
              let host = url.host?.lowercased(),
              ReleaseConstants.allowedHosts.contains(host) else {
            throw ReleaseUpdaterError.untrustedRemoteURL(url.absoluteString)
        }
    }

    public static func parseSHA256Checksum(_ text: String, expectedArchiveName: String? = nil) -> String? {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count == 1, let line = lines.first else {
            return nil
        }
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let rawHex = parts.first else { return nil }
        let hex = rawHex.lowercased()
        guard hex.count == 64,
              hex.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
              }) else {
            return nil
        }
        if parts.count >= 2, let expectedName = expectedArchiveName {
            let fileToken = String(parts[1])
            let normalized = fileToken.hasPrefix("./") ? String(fileToken.dropFirst(2)) : fileToken
            let base = (normalized as NSString).lastPathComponent
            guard normalized == expectedName || base == expectedName else {
                return nil
            }
        }
        return hex
    }

    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65536) ?? Data()
            if chunk.isEmpty {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func checkForUpdate(
        currentVersionString: String = BuildVersion.version,
        transport: ReleaseTransport = URLSessionReleaseTransport()
    ) throws -> ReleaseCheckResult {
        guard let currentSemVer = ReleaseVersion.parseFlexible(currentVersionString) else {
            throw ReleaseUpdaterError.invalidResponse("invalid current version '\(currentVersionString)'")
        }
        let currentTag = currentSemVer.tagName
        let headers = [
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "MacDischarge/\(currentSemVer.bareString)"
        ]
        let (data, statusCode) = try transport.fetchData(
            from: ReleaseConstants.latestReleaseURL,
            headers: headers,
            maxBytes: ReleaseConstants.maxMetadataBytes
        )
        if statusCode == 404 {
            return .noPublishedRelease(currentVersion: currentTag)
        }
        if statusCode == 403 || statusCode == 429 {
            throw ReleaseUpdaterError.rateLimited(statusCode: statusCode)
        }
        guard (200...299).contains(statusCode) else {
            throw ReleaseUpdaterError.httpError(statusCode: statusCode)
        }

        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw ReleaseUpdaterError.invalidResponse("failed to decode GitHub Release JSON")
        }

        if payload.draft == true || payload.prerelease == true {
            return .noPublishedRelease(currentVersion: currentTag)
        }
        guard let remoteSemVer = ReleaseVersion.parseTag(payload.tagName) else {
            throw ReleaseUpdaterError.invalidResponse("non-SemVer release tag '\(payload.tagName)'")
        }

        // Anti-downgrade & same-version guard: strictly refuse remote <= current.
        if remoteSemVer <= currentSemVer {
            return .upToDate(currentVersion: currentTag, remoteVersion: remoteSemVer.tagName)
        }

        let expectedArchiveName = "mac-discharge-\(remoteSemVer.tagName)-macos-arm64.tar.gz"
        let expectedChecksumName = "\(expectedArchiveName).sha256"

        guard let archiveAsset = payload.assets.first(where: { $0.name == expectedArchiveName }),
              let checksumAsset = payload.assets.first(where: { $0.name == expectedChecksumName }) else {
            throw ReleaseUpdaterError.missingAssets(tag: remoteSemVer.tagName)
        }

        if let archiveSize = archiveAsset.size, archiveSize > ReleaseConstants.maxArchiveBytes {
            throw ReleaseUpdaterError.assetTooLarge(
                name: expectedArchiveName,
                sizeBytes: archiveSize,
                maxBytes: ReleaseConstants.maxArchiveBytes
            )
        }
        if let checksumSize = checksumAsset.size, checksumSize > ReleaseConstants.maxChecksumBytes {
            throw ReleaseUpdaterError.assetTooLarge(
                name: expectedChecksumName,
                sizeBytes: checksumSize,
                maxBytes: ReleaseConstants.maxChecksumBytes
            )
        }

        guard let archiveURL = URL(string: archiveAsset.browserDownloadURL) else {
            throw ReleaseUpdaterError.untrustedRemoteURL(archiveAsset.browserDownloadURL)
        }
        guard let checksumURL = URL(string: checksumAsset.browserDownloadURL) else {
            throw ReleaseUpdaterError.untrustedRemoteURL(checksumAsset.browserDownloadURL)
        }
        try validateRemoteURL(archiveURL)
        try validateRemoteURL(checksumURL)

        let htmlURL: URL
        if let rawHTML = payload.htmlURL, let parsedHTML = URL(string: rawHTML) {
            try validateRemoteURL(parsedHTML)
            htmlURL = parsedHTML
        } else {
            htmlURL = URL(string: "https://github.com/\(ReleaseConstants.canonicalRepo)/releases/tag/\(remoteSemVer.tagName)")!
        }

        let (shaData, shaStatus) = try transport.fetchData(
            from: checksumURL,
            headers: ["User-Agent": "MacDischarge/\(currentSemVer.bareString)"],
            maxBytes: ReleaseConstants.maxChecksumBytes
        )
        if shaStatus == 403 || shaStatus == 429 {
            throw ReleaseUpdaterError.rateLimited(statusCode: shaStatus)
        }
        guard (200...299).contains(shaStatus) else {
            throw ReleaseUpdaterError.httpError(statusCode: shaStatus)
        }
        guard let shaText = String(data: shaData, encoding: .utf8),
              let expectedSHA = parseSHA256Checksum(shaText, expectedArchiveName: expectedArchiveName) else {
            throw ReleaseUpdaterError.invalidResponse("malformed .sha256 checksum asset")
        }

        let info = ReleaseInfo(
            tagName: remoteSemVer.tagName,
            version: remoteSemVer,
            htmlURL: htmlURL,
            archiveName: expectedArchiveName,
            archiveURL: archiveURL,
            archiveSizeBytes: archiveAsset.size,
            checksumName: expectedChecksumName,
            checksumURL: checksumURL,
            expectedSHA256: expectedSHA,
            publishedAtISO: payload.publishedAt
        )
        return .updateAvailable(info)
    }

    public static func createSecureStagingDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory.path
        let template = (base as NSString).appendingPathComponent("mac-discharge-upgrade.XXXXXX")
        var buf = Array(template.utf8CString)
        let dirURL: URL = try buf.withUnsafeMutableBufferPointer { ptr in
            guard let raw = mkdtemp(ptr.baseAddress) else {
                throw ReleaseUpdaterError.transportFailed("mkdtemp failed (errno=\(errno))")
            }
            if chmod(raw, 0o700) != 0 {
                let err = errno
                throw ReleaseUpdaterError.transportFailed("chmod 0700 failed (errno=\(err))")
            }
            return URL(fileURLWithPath: String(cString: raw), isDirectory: true)
        }
        return dirURL
    }

    public static func stageVerifiedRelease(
        _ info: ReleaseInfo,
        transport: ReleaseTransport = URLSessionReleaseTransport()
    ) throws -> StagedRelease {
        try validateRemoteURL(info.archiveURL)
        let stagingDir = try createSecureStagingDirectory()
        do {
            let archiveURL = stagingDir.appendingPathComponent(info.archiveName)
            _ = try transport.downloadFile(
                from: info.archiveURL,
                to: archiveURL,
                maxBytes: ReleaseConstants.maxArchiveBytes
            )
            let actualSHA = try sha256Hex(ofFileAt: archiveURL)
            guard actualSHA == info.expectedSHA256.lowercased() else {
                throw ReleaseUpdaterError.checksumMismatch(expected: info.expectedSHA256, actual: actualSHA)
            }
            try validateArchiveSafety(at: archiveURL)
            return StagedRelease(
                stagingDirURL: stagingDir,
                archiveURL: archiveURL,
                expectedSHA256: actualSHA,
                release: info
            )
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            throw error
        }
    }

    public static func validateArchiveSafety(at tarURL: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: tarURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw ReleaseUpdaterError.unsafeArchive("archive file does not exist")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: tarURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size <= ReleaseConstants.maxArchiveBytes else {
            throw ReleaseUpdaterError.unsafeArchive("archive size \(size) out of allowed bounds")
        }

        let tvOut = try runTool("/usr/bin/tar", args: ["-tvzf", tarURL.path])
        let tzOut = try runTool("/usr/bin/tar", args: ["-tzf", tarURL.path])

        let tvLines = tvOut.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init).filter { !$0.isEmpty }
        let tzLines = tzOut.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init).filter { !$0.isEmpty }

        guard !tvLines.isEmpty, !tzLines.isEmpty else {
            throw ReleaseUpdaterError.unsafeArchive("archive listing is empty")
        }
        guard tvLines.count == tzLines.count else {
            throw ReleaseUpdaterError.unsafeArchive("archive entry count mismatch")
        }

        for line in tvLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let modeField = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
                  let typeChar = modeField.first,
                  (typeChar == "-" || typeChar == "d") else {
                throw ReleaseUpdaterError.unsafeArchive("unsupported tar entry type (symlinks, hardlinks, and special files are blocked)")
            }
        }

        var normalizedEntries = Set<String>()
        var hasAppBundle = false

        for rawPath in tzLines {
            if rawPath.hasPrefix("/") {
                throw ReleaseUpdaterError.unsafeArchive("absolute path rejected: \(rawPath)")
            }
            let components = rawPath.split(separator: "/", omittingEmptySubsequences: false)
            if components.contains("..") {
                throw ReleaseUpdaterError.unsafeArchive("path traversal '..' rejected: \(rawPath)")
            }
            var normalized = rawPath
            while normalized.hasPrefix("./") {
                normalized.removeFirst(2)
            }
            while normalized.hasSuffix("/") {
                normalized.removeLast()
            }
            if !normalized.isEmpty && normalized != "." {
                normalizedEntries.insert(normalized)
                if normalized == "MacDischarge.app" || normalized.hasPrefix("MacDischarge.app/") {
                    hasAppBundle = true
                }
            }
        }

        let requiredFiles = [
            "scripts/install.sh",
            "bin/mac-discharge",
            "bin/mac-discharge-daemon"
        ]
        for req in requiredFiles {
            guard normalizedEntries.contains(req) else {
                throw ReleaseUpdaterError.unsafeArchive("missing required archive entry '\(req)'")
            }
        }
        guard hasAppBundle else {
            throw ReleaseUpdaterError.unsafeArchive("missing required archive entry 'MacDischarge.app'")
        }
    }

    public static func shellSingleQuote(_ value: String) -> String {
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func buildRootUpgradeScript(useUpgradeLog: Bool) -> String {
        let installExec = useUpgradeLog
            ? """
            if [[ -L /var/log/mac-discharge-upgrade.log ]]; then
                rm -f /var/log/mac-discharge-upgrade.log
            fi
            /bin/bash "$STAGE_ROOT/pkg/scripts/install.sh" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"} >/var/log/mac-discharge-upgrade.log 2>&1
            """
            : """
            /bin/bash "$STAGE_ROOT/pkg/scripts/install.sh" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"}
            """

        return """
        set -euo pipefail
        trap '' HUP PIPE
        TAR_PATH="$1"
        EXPECTED_SHA="$2"
        NO_LAUNCH="${3:-0}"
        [[ "$EXPECTED_SHA" =~ ^[0-9a-f]{64}$ ]] || { echo "Error: invalid SHA-256 format" >&2; exit 1; }
        [[ -f "$TAR_PATH" && ! -L "$TAR_PATH" ]] || { echo "Error: staged archive missing or symlink" >&2; exit 1; }
        SUPPORT_DIR="/Library/Application Support/MacDischarge"
        [[ ! -L "$SUPPORT_DIR" ]] || { echo "Error: invalid symlink $SUPPORT_DIR" >&2; exit 1; }
        mkdir -p "$SUPPORT_DIR"
        chown root:wheel "$SUPPORT_DIR"
        chmod 0755 "$SUPPORT_DIR"
        STAGE_ROOT="$(mktemp -d "$SUPPORT_DIR/.upgrade.XXXXXX")"
        chown root:wheel "$STAGE_ROOT"
        chmod 0700 "$STAGE_ROOT"
        trap 'rm -rf "$STAGE_ROOT"' EXIT
        cp -f -- "$TAR_PATH" "$STAGE_ROOT/release.tar.gz"
        chmod 0600 "$STAGE_ROOT/release.tar.gz"
        ACTUAL_SHA="$(/usr/bin/shasum -a 256 "$STAGE_ROOT/release.tar.gz" | /usr/bin/awk '{print tolower($1)}')"
        if [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
            echo "Error: SHA-256 verification failed in root staging" >&2
            exit 1
        fi
        /usr/bin/tar -tvzf "$STAGE_ROOT/release.tar.gz" | /usr/bin/awk 'NF == 0 { next } { t = substr($1, 1, 1); if (t != "-" && t != "d") exit 1 }'
        /usr/bin/tar -tzf "$STAGE_ROOT/release.tar.gz" | /usr/bin/awk 'BEGIN { n = 0 } /^\\// { exit 1 } /(^|\\/)\\.\\.(\\/|$)/ { exit 1 } { n++ } END { if (n == 0) exit 1 }'
        mkdir -p "$STAGE_ROOT/pkg"
        chmod 0700 "$STAGE_ROOT/pkg"
        /usr/bin/tar -xzf "$STAGE_ROOT/release.tar.gz" -C "$STAGE_ROOT/pkg" --no-same-owner --no-same-permissions
        chown -R root:wheel "$STAGE_ROOT/pkg"
        INSTALL_ARGS=()
        if [[ "$NO_LAUNCH" == "1" ]]; then
            INSTALL_ARGS+=(--no-launch)
        fi
        \(installExec)
        """
    }

    public static func runPrivilegedGUIUpgrade(staged: StagedRelease, noLaunch: Bool = false) throws {
        defer { staged.cleanup() }
        let rootScript = buildRootUpgradeScript(useUpgradeLog: true)
        let rootCmd = [
            "/bin/bash -c",
            shellSingleQuote(rootScript),
            "--",
            shellSingleQuote(staged.archiveURL.path),
            shellSingleQuote(staged.expectedSHA256),
            noLaunch ? "1" : "0"
        ].joined(separator: " ")

        let appleScript = """
        on run argv
            set rootCmd to item 1 of argv
            try
                do shell script rootCmd with administrator privileges
                return "OK"
            on error errMsg number errNum
                if errNum is -128 then
                    return "CANCELED"
                end if
                return "ERR:" & errNum & ":" & errMsg
            end try
        end run
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript, rootCmd]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            throw ReleaseUpdaterError.upgradeFailed(error.localizedDescription)
        }
        proc.waitUntilExit()

        let stdoutStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderrStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if stdoutStr == "CANCELED" {
            throw ReleaseUpdaterError.privilegeCanceled
        }
        if stdoutStr == "OK" && proc.terminationStatus == 0 {
            return
        }
        let detail = stdoutStr.hasPrefix("ERR:") ? String(stdoutStr.dropFirst(4)) : (!stderrStr.isEmpty ? stderrStr : stdoutStr)
        throw ReleaseUpdaterError.upgradeFailed(detail.isEmpty ? "exit \(proc.terminationStatus)" : detail)
    }

    public static func runPrivilegedCLIUpgrade(staged: StagedRelease, noLaunch: Bool = false) throws {
        defer { staged.cleanup() }
        let rootScript = buildRootUpgradeScript(useUpgradeLog: false)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = [
            "--",
            "/bin/bash",
            "-c",
            rootScript,
            "--",
            staged.archiveURL.path,
            staged.expectedSHA256,
            noLaunch ? "1" : "0"
        ]
        do {
            try proc.run()
        } catch {
            throw ReleaseUpdaterError.upgradeFailed(error.localizedDescription)
        }
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw ReleaseUpdaterError.upgradeFailed("sudo exited with status \(proc.terminationStatus)")
        }
    }

    private static func runTool(_ executable: String, args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            throw ReleaseUpdaterError.unsafeArchive("failed to run \(executable): \(error.localizedDescription)")
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ReleaseUpdaterError.unsafeArchive(errText.isEmpty ? "tar exited with status \(proc.terminationStatus)" : errText)
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }
}
