import CSMCBridge
import Darwin
import Foundation
import IPCProtocol

public struct ConsoleUserTarget: Equatable {
    public let uid: uid_t
    public let gid: gid_t
    public let username: String
    public let homeDirectory: String

    public init(uid: uid_t, gid: gid_t = 20, username: String, homeDirectory: String) {
        self.uid = uid
        self.gid = gid
        self.username = username
        self.homeDirectory = homeDirectory
    }
}

public enum DaemonUpgradeOutcome: Equatable {
    case upToDate(currentVersion: String, remoteVersion: String?)
    case noPublishedRelease(currentVersion: String)
    case upgraded(currentVersion: String, release: ReleaseInfo)
}

public struct DaemonUpgradeEnvironment {
    public var supportDir: String
    public var allowedClientsPath: String
    public var installedDaemonPath: String
    public var rootHierarchyCheckPaths: [(path: String, forbidGroupWrite: Bool)]
    public var requireRootOwnership: Bool
    public var currentVersionProvider: () -> String
    public var transportFactory: () -> ReleaseTransport
    public var consoleUserResolver: () throws -> ConsoleUserTarget
    public var stopMenuBarAppHandler: (uid_t) -> Void
    public var prepareUpgradeHandoff: (Int) throws -> PowerStatus
    public var cancelUpgradeHandoff: () -> Void
    public var schedulePostUpgradeRestart: (_ appPath: String, _ consoleUID: uid_t, _ noLaunch: Bool) -> Void

    public init(
        supportDir: String = AppConstants.supportDir,
        allowedClientsPath: String = AppConstants.allowedClientsPath,
        installedDaemonPath: String = AppConstants.installedDaemonPath,
        rootHierarchyCheckPaths: [(path: String, forbidGroupWrite: Bool)] = [
            ("/usr", false),
            ("/usr/local", false),
            ("/usr/local/libexec", true),
            ("/Library", false),
            ("/Library/Application Support", false),
            (AppConstants.supportDir, true)
        ],
        requireRootOwnership: Bool = true,
        currentVersionProvider: @escaping () -> String = { BuildVersion.version },
        transportFactory: @escaping () -> ReleaseTransport = { URLSessionReleaseTransport() },
        consoleUserResolver: @escaping () throws -> ConsoleUserTarget = DaemonSelfUpdater.resolveLiveConsoleUser,
        stopMenuBarAppHandler: @escaping (uid_t) -> Void = DaemonSelfUpdater.stopLiveMenuBarApp(uid:),
        prepareUpgradeHandoff: @escaping (Int) throws -> PowerStatus,
        cancelUpgradeHandoff: @escaping () -> Void = {},
        schedulePostUpgradeRestart: @escaping (_ appPath: String, _ consoleUID: uid_t, _ noLaunch: Bool) -> Void
    ) {
        self.supportDir = supportDir
        self.allowedClientsPath = allowedClientsPath
        self.installedDaemonPath = installedDaemonPath
        self.rootHierarchyCheckPaths = rootHierarchyCheckPaths
        self.requireRootOwnership = requireRootOwnership
        self.currentVersionProvider = currentVersionProvider
        self.transportFactory = transportFactory
        self.consoleUserResolver = consoleUserResolver
        self.stopMenuBarAppHandler = stopMenuBarAppHandler
        self.prepareUpgradeHandoff = prepareUpgradeHandoff
        self.cancelUpgradeHandoff = cancelUpgradeHandoff
        self.schedulePostUpgradeRestart = schedulePostUpgradeRestart
    }
}

public final class DaemonSelfUpdater {
    private let env: DaemonUpgradeEnvironment
    private let upgradeLock = NSLock()
    private var completedUpgrade: (currentVersion: String, release: ReleaseInfo)?
    private var pendingPostUpgradeRestart: (appPath: String, consoleUID: uid_t, noLaunch: Bool)?

    public init(environment: DaemonUpgradeEnvironment) {
        self.env = environment
    }

    public func takePendingPostUpgradeRestart() -> (appPath: String, consoleUID: uid_t, noLaunch: Bool)? {
        upgradeLock.lock()
        defer { upgradeLock.unlock() }
        let pending = pendingPostUpgradeRestart
        pendingPostUpgradeRestart = nil
        return pending
    }

    /// Serialized, zero-client-input self-upgrade pipeline.
    public func applyUpgrade(noLaunch: Bool) throws -> DaemonUpgradeOutcome {
        upgradeLock.lock()
        defer { upgradeLock.unlock() }

        if let done = completedUpgrade {
            return .upgraded(currentVersion: done.currentVersion, release: done.release)
        }

        let rawCurrentVersion = env.currentVersionProvider()
        guard let currentSemVer = ReleaseVersion.parseFlexible(rawCurrentVersion) else {
            throw ReleaseUpdaterError.invalidResponse("invalid daemon version '\(rawCurrentVersion)'")
        }
        let currentTag = currentSemVer.tagName
        let transport = env.transportFactory()

        let checkResult = try ReleaseUpdater.checkForUpdate(
            currentVersionString: rawCurrentVersion,
            transport: transport
        )
        switch checkResult {
        case .upToDate(let current, let remote):
            return .upToDate(currentVersion: current, remoteVersion: remote)
        case .noPublishedRelease(let current):
            return .noPublishedRelease(currentVersion: current)
        case .updateAvailable(let info):
            guard info.version > currentSemVer else {
                return .upToDate(currentVersion: currentTag, remoteVersion: info.tagName)
            }
            try performVerifiedInstall(info: info, transport: transport, noLaunch: noLaunch)
            completedUpgrade = (currentVersion: currentTag, release: info)
            return .upgraded(currentVersion: currentTag, release: info)
        }
    }

    private func performVerifiedInstall(
        info: ReleaseInfo,
        transport: ReleaseTransport,
        noLaunch: Bool
    ) throws {
        for item in env.rootHierarchyCheckPaths {
            try Self.verifyDirIfPresent(
                path: item.path,
                forbidGroupWrite: item.forbidGroupWrite,
                requireRootOwned: env.requireRootOwnership
            )
        }

        let daemonDirPath = (env.installedDaemonPath as NSString).deletingLastPathComponent
        let allowlistDirPath = (env.allowedClientsPath as NSString).deletingLastPathComponent
        for dirPath in Set([env.supportDir, allowlistDirPath, daemonDirPath]) {
            try Self.ensureRootDirectory(path: dirPath, requireRootOwned: env.requireRootOwnership)
        }

        // 1. Download, extract, verify signatures & CDHashes inside a private 0700 root staging directory.
        let stagePath = try Self.createRootStagingDir(inside: env.supportDir)
        defer { try? FileManager.default.removeItem(atPath: stagePath) }

        try ReleaseUpdater.validateRemoteURL(info.archiveURL)
        let archiveURL = URL(fileURLWithPath: stagePath, isDirectory: true).appendingPathComponent("release.tar.gz")
        _ = try transport.downloadFile(
            from: info.archiveURL,
            to: archiveURL,
            maxBytes: ReleaseConstants.maxArchiveBytes
        )
        _ = chmod(archiveURL.path, 0o600)
        try ReleaseUpdater.validateArchiveSafety(at: archiveURL)

        let pkgPath = (stagePath as NSString).appendingPathComponent("pkg")
        guard Darwin.mkdir(pkgPath, 0o700) == 0 else {
            throw ReleaseUpdaterError.upgradeFailed("mkdir pkg failed (errno=\(errno))")
        }
        try Self.runCheckedProcess(
            executable: "/usr/bin/tar",
            arguments: ["-xzf", archiveURL.path, "-C", pkgPath, "--no-same-owner", "--no-same-permissions"],
            errorLabel: "tar extract"
        )
        if geteuid() == 0 {
            try Self.runCheckedProcess(executable: "/usr/sbin/chown", arguments: ["-RP", "0:0", pkgPath], errorLabel: "chown pkg")
        }
        try Self.runCheckedProcess(executable: "/bin/chmod", arguments: ["-R", "go-w", pkgPath], errorLabel: "chmod pkg")

        let candidateAppPath = (pkgPath as NSString).appendingPathComponent("MacDischarge.app")
        let candidateAppBinPath = (candidateAppPath as NSString).appendingPathComponent("Contents/MacOS/MacDischarge")
        let candidateCLIPath = (pkgPath as NSString).appendingPathComponent("bin/mac-discharge")
        let candidateDaemonPath = (pkgPath as NSString).appendingPathComponent("bin/mac-discharge-daemon")

        try Self.verifyEntryTypeNotSymlink(path: candidateAppPath, expectDirectory: true)
        try Self.verifyEntryTypeNotSymlink(path: candidateAppBinPath, expectDirectory: false)
        try Self.verifyEntryTypeNotSymlink(path: candidateCLIPath, expectDirectory: false)
        try Self.verifyEntryTypeNotSymlink(path: candidateDaemonPath, expectDirectory: false)

        try Self.verifyCodeSignature(path: candidateAppPath, deep: true)
        try Self.verifyCodeSignature(path: candidateCLIPath, deep: false)
        try Self.verifyCodeSignature(path: candidateDaemonPath, deep: false)

        let appCDHash = try Self.extractVerifiedSHA256CDHash(binaryPath: candidateAppBinPath)
        let cliCDHash = try Self.extractVerifiedSHA256CDHash(binaryPath: candidateCLIPath)

        // 2. Stage root-owned allowlist + daemon binary BEFORE stopping the app or touching live paths.
        let targetUser = try env.consoleUserResolver()
        try Self.verifyTargetNotSymlink(path: env.allowedClientsPath)
        try Self.verifyTargetNotSymlink(path: env.installedDaemonPath)

        let allowlistData = Data("{\"cdhashes\":[\"\(appCDHash)\",\"\(cliCDHash)\"]}\n".utf8)
        let stagedAllowlistPath = try Self.stageRootFile(
            nearTargetPath: env.allowedClientsPath,
            contents: allowlistData,
            mode: 0o644
        )
        defer { _ = Darwin.unlink(stagedAllowlistPath) }

        let daemonBytes = try Data(contentsOf: URL(fileURLWithPath: candidateDaemonPath))
        let stagedDaemonPath = try Self.stageRootFile(
            nearTargetPath: env.installedDaemonPath,
            contents: daemonBytes,
            mode: 0o755
        )
        defer { _ = Darwin.unlink(stagedDaemonPath) }
        try Self.verifyCodeSignature(path: stagedDaemonPath, deep: false)

        // Grant read+traverse (never write) on stagePath/pkgPath so the privilege-dropped user child can copy client artifacts.
        guard chmod(stagePath, 0o755) == 0, chmod(pkgPath, 0o755) == 0 else {
            throw ReleaseUpdaterError.upgradeFailed("chmod 0755 on verified staging dir failed (errno=\(errno))")
        }

        // 3. Arm 30s state handoff, stop MenuBarApp, install user artifacts under kernel-dropped targetUser UID, and swap root files.
        do {
            _ = try env.prepareUpgradeHandoff(30)
        } catch {
            throw ReleaseUpdaterError.upgradeFailed("failed to arm upgrade state handoff: \(error.localizedDescription)")
        }

        env.stopMenuBarAppHandler(targetUser.uid)

        let userInstallRC = smc_install_user_artifacts(
            targetUser.uid,
            targetUser.gid,
            candidateAppPath,
            candidateCLIPath,
            targetUser.homeDirectory
        )
        guard userInstallRC == 0 else {
            env.cancelUpgradeHandoff()
            let existingAppPath = AppConstants.userApplicationsAppPath(home: targetUser.homeDirectory)
            if !noLaunch && FileManager.default.fileExists(atPath: existingAppPath) {
                Self.relaunchUserMenuBarApp(appPath: existingAppPath, consoleUID: targetUser.uid)
            }
            throw ReleaseUpdaterError.upgradeFailed("user artifact install failed (rc=\(userInstallRC))")
        }

        let previousAllowlist = try? Data(contentsOf: URL(fileURLWithPath: env.allowedClientsPath))
        guard Darwin.rename(stagedAllowlistPath, env.allowedClientsPath) == 0 else {
            let err = errno
            env.cancelUpgradeHandoff()
            throw ReleaseUpdaterError.upgradeFailed("atomic rename of allowed_clients.json failed (errno=\(err))")
        }
        guard Darwin.rename(stagedDaemonPath, env.installedDaemonPath) == 0 else {
            let err = errno
            if let oldAllow = previousAllowlist,
               let restoreTmp = try? Self.stageRootFile(nearTargetPath: env.allowedClientsPath, contents: oldAllow, mode: 0o644) {
                _ = Darwin.rename(restoreTmp, env.allowedClientsPath)
            }
            env.cancelUpgradeHandoff()
            throw ReleaseUpdaterError.upgradeFailed("atomic rename of daemon binary failed (errno=\(err))")
        }

        let installedAppPath = AppConstants.userApplicationsAppPath(home: targetUser.homeDirectory)
        pendingPostUpgradeRestart = (installedAppPath, targetUser.uid, noLaunch)
        env.schedulePostUpgradeRestart(installedAppPath, targetUser.uid, noLaunch)
    }

    // MARK: - Console User, Signatures & Root Staging Helpers

    public static func resolveLiveConsoleUser() throws -> ConsoleUserTarget {
        var consoleStat = stat()
        guard lstat("/dev/console", &consoleStat) == 0, consoleStat.st_uid >= 500 else {
            throw ReleaseUpdaterError.upgradeFailed("active console user must have uid >= 500")
        }
        let uid = consoleStat.st_uid

        var pwd = passwd()
        var pwdPtr: UnsafeMutablePointer<passwd>? = nil
        var pwBuf = [CChar](repeating: 0, count: 4096)
        guard getpwuid_r(uid, &pwd, &pwBuf, pwBuf.count, &pwdPtr) == 0,
              pwdPtr != nil,
              let cName = pwd.pw_name else {
            throw ReleaseUpdaterError.upgradeFailed("unable to resolve account record for uid \(uid)")
        }
        let username = String(cString: cName)
        guard !username.isEmpty, username != "root", username != "loginwindow",
              username.utf8.allSatisfy({
                  ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) ||
                  ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D
              }) else {
            throw ReleaseUpdaterError.upgradeFailed("invalid console username '\(username)'")
        }

        let dsclOut = try runCheckedProcess(
            executable: "/usr/bin/dscl",
            arguments: [".", "-read", "/Users/\(username)", "NFSHomeDirectory"],
            errorLabel: "dscl NFSHomeDirectory"
        )
        guard let home = parseDSCLHomeDirectory(dsclOut) else {
            throw ReleaseUpdaterError.upgradeFailed("missing NFSHomeDirectory for '\(username)'")
        }
        let comps = (home as NSString).pathComponents
        guard comps.count >= 3, comps[0] == "/", comps[1] == "Users", !comps.contains(".."), !comps.contains(".") else {
            throw ReleaseUpdaterError.upgradeFailed("unsafe console home directory path")
        }
        var homeStat = stat()
        guard lstat(home, &homeStat) == 0,
              (homeStat.st_mode & S_IFMT) == S_IFDIR,
              homeStat.st_uid == uid,
              (homeStat.st_mode & S_IWOTH) == 0 else {
            throw ReleaseUpdaterError.upgradeFailed("console home directory failed ownership or symlink check")
        }
        return ConsoleUserTarget(uid: uid, gid: pwd.pw_gid, username: username, homeDirectory: home)
    }

    public static func parseDSCLHomeDirectory(_ rawOutput: String) -> String? {
        for rawLine in rawOutput.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("NFSHomeDirectory:") {
                let rest = trimmed.dropFirst("NFSHomeDirectory:".count).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return rest }
            } else if trimmed.hasPrefix("/") {
                return trimmed
            }
        }
        return nil
    }

    public static func stopLiveMenuBarApp(uid: uid_t) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        proc.arguments = ["-u", String(uid), "-x", "MacDischarge"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
        usleep(150_000)
    }

    public static func relaunchUserMenuBarApp(appPath: String, consoleUID: uid_t) {
        guard consoleUID >= 500 else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["asuser", String(consoleUID), "/usr/bin/open", appPath]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        guard (try? proc.run()) != nil else { return }
        if done.wait(timeout: .now() + 3.0) == .timedOut {
            proc.terminate()
        }
    }

    public static func verifyCodeSignature(path: String, deep: Bool) throws {
        var args = ["--verify", "--strict"]
        if deep { args.insert("--deep", at: 1) }
        args.append(path)
        do {
            _ = try runCheckedProcess(executable: "/usr/bin/codesign", arguments: args, errorLabel: "codesign verify")
        } catch let ReleaseUpdaterError.upgradeFailed(detail) {
            throw ReleaseUpdaterError.unsafeArchive("code signature verification failed: \(detail)")
        }
    }

    public static func extractVerifiedSHA256CDHash(binaryPath: String) throws -> String {
        let res = try runProcess(executable: "/usr/bin/codesign", arguments: ["-dvvv", binaryPath], timeoutSeconds: 30)
        guard res.status == 0 else {
            throw ReleaseUpdaterError.unsafeArchive("codesign -dvvv exited with status \(res.status)")
        }
        for rawLine in (res.stderr + "\n" + res.stdout).split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            if rawLine.hasPrefix("CDHash=") {
                let h = String(rawLine.dropFirst("CDHash=".count)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard h.count == 40, h.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else {
                    throw ReleaseUpdaterError.unsafeArchive("invalid SHA-256 CDHash format '\(h)'")
                }
                return h
            }
        }
        throw ReleaseUpdaterError.unsafeArchive("missing CDHash in codesign output")
    }

    private static func verifyDirIfPresent(path: String, forbidGroupWrite: Bool, requireRootOwned: Bool) throws {
        var st = stat()
        if lstat(path, &st) != 0 {
            if errno == ENOENT { return }
            throw ReleaseUpdaterError.upgradeFailed("lstat failed for \(path) (errno=\(errno))")
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw ReleaseUpdaterError.upgradeFailed("expected directory (not symlink) at \(path)")
        }
        if requireRootOwned && st.st_uid != 0 {
            throw ReleaseUpdaterError.upgradeFailed("non-root directory rejected: \(path)")
        }
        if (st.st_mode & S_IWOTH) != 0 || (forbidGroupWrite && (st.st_mode & S_IWGRP) != 0) {
            throw ReleaseUpdaterError.upgradeFailed("writable directory permissions rejected: \(path)")
        }
    }

    private static func ensureRootDirectory(path: String, requireRootOwned: Bool) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        if geteuid() == 0 && requireRootOwned {
            _ = Darwin.chown(path, 0, 0)
        }
        _ = Darwin.chmod(path, 0o755)
        try verifyDirIfPresent(path: path, forbidGroupWrite: true, requireRootOwned: requireRootOwned)
    }

    private static func createRootStagingDir(inside supportDir: String) throws -> String {
        var buf = Array(((supportDir as NSString).appendingPathComponent(".upgrade.XXXXXX")).utf8CString)
        let path: String = try buf.withUnsafeMutableBufferPointer { ptr in
            guard let raw = mkdtemp(ptr.baseAddress) else {
                throw ReleaseUpdaterError.upgradeFailed("mkdtemp failed (errno=\(errno))")
            }
            return String(cString: raw)
        }
        if geteuid() == 0 { _ = Darwin.chown(path, 0, 0) }
        guard Darwin.chmod(path, 0o700) == 0 else {
            try? FileManager.default.removeItem(atPath: path)
            throw ReleaseUpdaterError.upgradeFailed("chmod 0700 on staging dir failed")
        }
        return path
    }

    private static func verifyEntryTypeNotSymlink(path: String, expectDirectory: Bool) throws {
        var st = stat()
        guard lstat(path, &st) == 0,
              (st.st_mode & S_IFMT) == (expectDirectory ? S_IFDIR : S_IFREG) else {
            throw ReleaseUpdaterError.unsafeArchive("missing or invalid archive entry '\((path as NSString).lastPathComponent)'")
        }
    }

    private static func verifyTargetNotSymlink(path: String) throws {
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFREG {
            throw ReleaseUpdaterError.upgradeFailed("refusing non-regular target '\(path)'")
        }
    }

    private static func stageRootFile(nearTargetPath targetPath: String, contents: Data, mode: mode_t) throws -> String {
        let dir = (targetPath as NSString).deletingLastPathComponent
        let base = (targetPath as NSString).lastPathComponent
        let tmpPath = (dir as NSString).appendingPathComponent(".\(base).stage.\(UUID().uuidString)")
        let fd = Darwin.open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw ReleaseUpdaterError.upgradeFailed("open('\(tmpPath)') failed (errno=\(errno))")
        }
        var ok = false
        defer {
            Darwin.close(fd)
            if !ok { _ = Darwin.unlink(tmpPath) }
        }
        guard ipcWriteAllFD(fd, data: contents) else {
            throw ReleaseUpdaterError.upgradeFailed("write('\(tmpPath)') failed (errno=\(errno))")
        }
        _ = fsync(fd)
        if geteuid() == 0 {
            guard fchown(fd, 0, 0) == 0 else {
                throw ReleaseUpdaterError.upgradeFailed("fchown('\(tmpPath)') failed (errno=\(errno))")
            }
        }
        guard fchmod(fd, mode) == 0 else {
            throw ReleaseUpdaterError.upgradeFailed("fchmod('\(tmpPath)') failed (errno=\(errno))")
        }
        ok = true
        return tmpPath
    }

    private static func runProcess(
        executable: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = 60
    ) throws -> (stdout: String, stderr: String, status: Int32) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let exitSem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exitSem.signal() }
        do {
            try proc.run()
        } catch {
            throw ReleaseUpdaterError.upgradeFailed("\(executable) launch failed: \(error.localizedDescription)")
        }
        let ioGroup = DispatchGroup()
        var outData = Data()
        var errData = Data()
        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async { outData = outPipe.fileHandleForReading.readDataToEndOfFile(); ioGroup.leave() }
        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); ioGroup.leave() }
        if exitSem.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            proc.terminate()
            _ = ioGroup.wait(timeout: .now() + 2.0)
            throw ReleaseUpdaterError.upgradeFailed("\(executable) timed out")
        }
        ioGroup.wait()
        return (String(data: outData, encoding: .utf8) ?? "", String(data: errData, encoding: .utf8) ?? "", proc.terminationStatus)
    }

    @discardableResult
    private static func runCheckedProcess(executable: String, arguments: [String], errorLabel: String) throws -> String {
        let res = try runProcess(executable: executable, arguments: arguments)
        guard res.status == 0 else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ReleaseUpdaterError.upgradeFailed("\(errorLabel) failed: \(detail.isEmpty ? "exit \(res.status)" : detail)")
        }
        return res.stdout
    }
}
