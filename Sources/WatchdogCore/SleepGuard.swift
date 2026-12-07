import CSMCBridge
import Foundation
import IPCProtocol

public protocol SleepSettingBackend {
    // Tri-state reader: true = SleepDisabled active, false = normal sleep, nil = read failure.
    func readSleepDisabled() -> Bool?
    func setSleepDisabled(_ disabled: Bool) throws
}

public enum SleepGuardError: Error, LocalizedError, Equatable {
    case pmsetFailed(Int32, String)
    case pmsetTimedOut
    case readFailed
    case readbackMismatch(expected: Bool, actual: Bool?)
    case corruptSnapshot
    case externallyCleared

    public var errorCode: String {
        switch self {
        case .pmsetFailed, .externallyCleared:
            return IPCErrorCode.sleepGuardFailed
        case .pmsetTimedOut:
            return IPCErrorCode.sleepGuardTimedOut
        case .readFailed:
            return IPCErrorCode.sleepGuardReadFailed
        case .readbackMismatch:
            return IPCErrorCode.sleepGuardReadbackMismatch
        case .corruptSnapshot:
            return IPCErrorCode.sleepGuardCorruptSnapshot
        }
    }

    public var errorDescription: String? {
        switch self {
        case .pmsetFailed(let code, let detail):
            return detail.isEmpty
                ? "pmset disablesleep failed (exit \(code))"
                : "pmset disablesleep failed (exit \(code)): \(detail)"
        case .pmsetTimedOut:
            return "Timed out executing pmset disablesleep (5s)"
        case .readFailed:
            return "Unable to read IOPMrootDomain SleepDisabled state"
        case .readbackMismatch(let expected, let actual):
            let actStr = actual.map { "\($0)" } ?? "unreadable"
            return "SleepDisabled read-back mismatch (expected \(expected), actual \(actStr))"
        case .corruptSnapshot:
            return "Sleep snapshot file is corrupt; preserved without clobbering system sleep settings"
        case .externallyCleared:
            return "SleepDisabled was cleared externally; paused keep-awake without re-forcing pmset"
        }
    }
}

public final class LiveSleepSettingBackend: SleepSettingBackend {
    private let settleTimeout: TimeInterval
    private let pollInterval: TimeInterval

    public init(settleTimeout: TimeInterval = 1.5, pollInterval: TimeInterval = 0.025) {
        self.settleTimeout = settleTimeout
        self.pollInterval = pollInterval
    }

    public static func waitForPropagation(
        expected: Bool,
        timeout: TimeInterval,
        pollInterval: TimeInterval,
        uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        read: () -> Bool?
    ) -> Bool? {
        var latest = read()
        if latest == expected || timeout <= 0 {
            return latest
        }
        let deadline = uptime() + timeout
        let step = max(pollInterval, 0.001)
        while latest != expected {
            let remaining = deadline - uptime()
            if remaining <= 0 {
                break
            }
            sleep(min(step, remaining))
            latest = read()
        }
        return latest
    }

    public func readSleepDisabled() -> Bool? {
        let rc = smc_get_sleep_disabled()
        if rc == 1 { return true }
        if rc == 0 { return false }
        return nil
    }

    public func setSleepDisabled(_ disabled: Bool) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
        let devNullOut = FileHandle(forWritingAtPath: "/dev/null") ?? FileHandle.nullDevice
        let devNullErr = FileHandle(forWritingAtPath: "/dev/null") ?? FileHandle.nullDevice
        proc.standardOutput = devNullOut
        proc.standardError = devNullErr

        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            sem.signal()
        }

        try proc.run()
        let waitResult = sem.wait(timeout: .now() + 5.0)
        if waitResult == .timedOut {
            proc.terminate()
            _ = sem.wait(timeout: .now() + 0.5)
            throw SleepGuardError.pmsetTimedOut
        }
        if proc.terminationStatus != 0 {
            throw SleepGuardError.pmsetFailed(proc.terminationStatus, "")
        }

        // pmset notifies powerd asynchronously and may exit 0 before IOPMrootDomain's
        // SleepDisabled property updates; wait briefly for propagation before read-back.
        _ = Self.waitForPropagation(
            expected: disabled,
            timeout: settleTimeout,
            pollInterval: pollInterval,
            read: { self.readSleepDisabled() }
        )
    }
}

public protocol SleepGuardProtocol: AnyObject {
    // True while SleepGuard is active for the current session (either sole owner or observing preexisting external SleepDisabled).
    var isHeld: Bool { get }
    // True ONLY when MacDischarge itself changed SleepDisabled from false -> true (weSetIt == true).
    var ownsSleepDisabled: Bool { get }
    var currentSleepDisabled: Bool { get }
    var hasPendingSnapshot: Bool { get }
    func readSleepDisabled() -> Bool?
    @discardableResult func recoverPendingSnapshot() -> Bool
    func acquire() throws
    @discardableResult func release() -> Bool
    @discardableResult func emergencyRestore() -> Bool
}

public extension SleepGuardProtocol {
    var ownsSleepDisabled: Bool { isHeld }
}

private struct SleepSnapshot: Codable {
    var previousSleepDisabled: Bool
    var weSetIt: Bool?
    var bootUUID: String?

    var effectiveWeSetIt: Bool {
        return weSetIt ?? (!previousSleepDisabled)
    }
}

// Non-clobbering SleepGuard state machine (coexists cleanly with external sleep managers like Clam Guard):
// - If SleepDisabled is ALREADY true externally on acquire(), records external ownership (weSetIt = false) and writes 0 pmset calls.
// - On release(), writes `pmset -a disablesleep 0` ONLY when weSetIt == true (verified ownership).
// - If SleepDisabled drops to false mid-session while held, NEVER re-forces `1` — clears session state and throws `.externallyCleared`
//   so WatchdogLogic restores CHIE=0x00 and exits clamshell discharge safely (`autoRestoredReason = "external_sleep_restored"`).
// - In emergencyRestore(), NEVER blind-writes `0` unless a valid snapshot (or active in-memory ownership) proves `weSetIt == true`.
public final class SleepGuard: SleepGuardProtocol {
    private let backend: SleepSettingBackend
    private let snapshotPath: String
    private let bootUUIDProvider: () -> String?
    private let lock = NSLock()
    private var held = false
    private var weSetIt = false

    public init(
        backend: SleepSettingBackend,
        snapshotPath: String = AppConstants.sleepSnapshotPath,
        bootUUIDProvider: @escaping () -> String? = {
            var buf = [CChar](repeating: 0, count: 128)
            return smc_get_boot_uuid(&buf, buf.count) ? String(cString: buf) : nil
        }
    ) {
        self.backend = backend
        self.snapshotPath = snapshotPath
        self.bootUUIDProvider = bootUUIDProvider
    }

    public var isHeld: Bool {
        lock.lock()
        defer { lock.unlock() }
        return held
    }

    public var ownsSleepDisabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return held && weSetIt
    }

    public func readSleepDisabled() -> Bool? {
        return backend.readSleepDisabled()
    }

    public var currentSleepDisabled: Bool {
        return backend.readSleepDisabled() ?? false
    }

    public var hasPendingSnapshot: Bool {
        return FileManager.default.fileExists(atPath: snapshotPath)
    }

    private func isSnapshotValidForCurrentBoot(_ snap: SleepSnapshot) -> Bool {
        guard let snapBoot = snap.bootUUID, !snapBoot.isEmpty,
              let curBoot = bootUUIDProvider(), !curBoot.isEmpty else {
            return true
        }
        return snapBoot == curBoot
    }

    @discardableResult
    public func recoverPendingSnapshot() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let url = URL(fileURLWithPath: snapshotPath)
        guard FileManager.default.fileExists(atPath: snapshotPath) else {
            return true
        }
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(SleepSnapshot.self, from: data) else {
            // Preserve malformed snapshot during runtime without clobbering system settings.
            return false
        }

        // If snapshot did not set SleepDisabled (external owner) or belongs to a stale boot where
        // an external manager may now own SleepDisabled, clean up without clobbering pmset.
        guard snap.effectiveWeSetIt && isSnapshotValidForCurrentBoot(snap) else {
            guard backend.readSleepDisabled() != nil else {
                return false
            }
            try? FileManager.default.removeItem(at: url)
            held = false
            weSetIt = false
            return true
        }

        guard let current = backend.readSleepDisabled() else {
            return false
        }
        if current {
            do {
                try backend.setSleepDisabled(false)
            } catch {
                return false
            }
            guard backend.readSleepDisabled() == false else {
                return false
            }
        }
        try? FileManager.default.removeItem(at: url)
        held = false
        weSetIt = false
        return true
    }

    public func acquire() throws {
        lock.lock()
        defer { lock.unlock() }

        guard let current = backend.readSleepDisabled() else {
            throw SleepGuardError.readFailed
        }

        let url = URL(fileURLWithPath: snapshotPath)

        // Mid-session check: if an external actor (e.g. Clam Guard or user) cleared SleepDisabled to 0
        // while we were holding it, do NOT re-force 1! Drop hold and notify caller to restore CHIE=0x00.
        if held {
            if !current {
                held = false
                weSetIt = false
                try? FileManager.default.removeItem(at: url)
                throw SleepGuardError.externallyCleared
            }
            return
        }

        // Check existing snapshot on disk before starting a new session.
        if FileManager.default.fileExists(atPath: snapshotPath) {
            guard let data = try? Data(contentsOf: url),
                  let snap = try? JSONDecoder().decode(SleepSnapshot.self, from: data) else {
                throw SleepGuardError.corruptSnapshot
            }
            if snap.effectiveWeSetIt && isSnapshotValidForCurrentBoot(snap) {
                if !current {
                    try backend.setSleepDisabled(true)
                    let after = backend.readSleepDisabled()
                    guard after == true else {
                        throw SleepGuardError.readbackMismatch(expected: true, actual: after)
                    }
                }
                held = true
                weSetIt = true
                return
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }

        // External preexisting SleepDisabled == true (e.g. Clam Guard): record weSetIt = false, zero pmset writes!
        if current {
            held = true
            weSetIt = false
            return
        }

        // SleepDisabled is currently false -> we become sole owner (weSetIt = true).
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let snap = SleepSnapshot(
            previousSleepDisabled: false,
            weSetIt: true,
            bootUUID: bootUUIDProvider()
        )
        let encoded = try JSONEncoder().encode(snap)
        try encoded.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshotPath)

        do {
            try backend.setSleepDisabled(true)
            let after = backend.readSleepDisabled()
            guard after == true else {
                throw SleepGuardError.readbackMismatch(expected: true, actual: after)
            }
        } catch {
            if case SleepGuardError.readbackMismatch = error {
                // Keep snapshot when pmset exited 0 and only read-back lagged behind powerd:
                // if powerd commits SleepDisabled=true moments later, the next acquire()
                // reclaims verified ownership instead of misclassifying our write as external.
            } else if backend.readSleepDisabled() == false {
                try? FileManager.default.removeItem(at: url)
            }
            throw error
        }

        held = true
        weSetIt = true
    }

    @discardableResult
    public func release() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let url = URL(fileURLWithPath: snapshotPath)
        let hasFile = FileManager.default.fileExists(atPath: snapshotPath)
        if !held && !hasFile {
            weSetIt = false
            return true
        }

        var shouldRestoreZero = weSetIt
        if hasFile {
            guard let data = try? Data(contentsOf: url),
                  let snap = try? JSONDecoder().decode(SleepSnapshot.self, from: data) else {
                // Corrupt snapshot during runtime: report failure without clobbering system sleep settings.
                return false
            }
            shouldRestoreZero = snap.effectiveWeSetIt && isSnapshotValidForCurrentBoot(snap)
        }

        // External owner held SleepDisabled before us: never write pmset on release!
        if !shouldRestoreZero {
            if hasFile {
                try? FileManager.default.removeItem(at: url)
            }
            held = false
            weSetIt = false
            return true
        }

        guard let current = backend.readSleepDisabled() else {
            return false
        }

        if current {
            do {
                try backend.setSleepDisabled(false)
            } catch {
                return false
            }
            guard backend.readSleepDisabled() == false else {
                return false
            }
        }

        try? FileManager.default.removeItem(at: url)
        held = false
        weSetIt = false
        return true
    }

    // One-shot emergency restore for --emergency-restore / uninstall.
    // Writes `disablesleep 0` ONLY when `sleep_snapshot.json` (or active in-memory ownership) proves
    // `weSetIt == true` for a valid boot/ownership. Never blind-writes `0` on missing/corrupt/external state!
    @discardableResult
    public func emergencyRestore() -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let current = backend.readSleepDisabled() else {
            return false
        }

        let url = URL(fileURLWithPath: snapshotPath)
        let hasFile = FileManager.default.fileExists(atPath: snapshotPath)

        if hasFile {
            guard let data = try? Data(contentsOf: url),
                  let snap = try? JSONDecoder().decode(SleepSnapshot.self, from: data) else {
                // Corrupt snapshot: cannot prove weSetIt == true.
                // If sleep is already enabled (current == false), safe to remove corrupt remnant;
                // if SleepDisabled is true, refuse to clobber potential external owner.
                if !current {
                    try? FileManager.default.removeItem(at: url)
                    held = false
                    weSetIt = false
                    return true
                }
                return false
            }

            if snap.effectiveWeSetIt && isSnapshotValidForCurrentBoot(snap) {
                if current {
                    do {
                        try backend.setSleepDisabled(false)
                    } catch {
                        return false
                    }
                    guard backend.readSleepDisabled() == false else {
                        return false
                    }
                }
                try? FileManager.default.removeItem(at: url)
                held = false
                weSetIt = false
                return true
            } else {
                try? FileManager.default.removeItem(at: url)
                held = false
                weSetIt = false
                return true
            }
        }

        if held && weSetIt {
            if current {
                do {
                    try backend.setSleepDisabled(false)
                } catch {
                    return false
                }
                guard backend.readSleepDisabled() == false else {
                    return false
                }
            }
            held = false
            weSetIt = false
            return true
        }

        // No snapshot & not owned by us: leave external SleepDisabled untouched!
        held = false
        weSetIt = false
        return true
    }
}
