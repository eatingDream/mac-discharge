import Darwin
import Foundation
import IPCProtocol

private enum PrivateStateFileIO {
    private static let systemSymlinkRoots: Set<String> = ["/tmp", "/var", "/etc"]

    static func posixError(_ code: Int32, path: String, detail: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [
                NSFilePathErrorKey: path,
                NSLocalizedDescriptionKey: "\(detail): \(path)"
            ]
        )
    }

    static func isSymlink(atPath path: String) -> Bool {
        var st = stat()
        if lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            return true
        }
        let url = URL(fileURLWithPath: path)
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            return true
        }
        return false
    }

    static func rejectSymlinkOrNonRegularIfPresent(atPath path: String) throws {
        if isSymlink(atPath: path) {
            throw posixError(ELOOP, path: path, detail: "Refusing symbolic link target")
        }
        var st = stat()
        if lstat(path, &st) == 0 {
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw posixError(ELOOP, path: path, detail: "Refusing symbolic link target")
            }
            if fileType != S_IFREG {
                throw posixError(EINVAL, path: path, detail: "Refusing non-regular file target")
            }
        } else if errno != ENOENT {
            throw posixError(errno, path: path, detail: "Failed to inspect target file")
        }
    }

    static func ensureSafeParentDirectory(for fileURL: URL) throws -> URL {
        let dirURL = fileURL.deletingLastPathComponent()
        let dirPath = dirURL.path
        if !systemSymlinkRoots.contains(dirPath) && isSymlink(atPath: dirPath) {
            throw posixError(ELOOP, path: dirPath, detail: "Refusing symbolic link parent directory")
        }
        var dirSt = stat()
        if lstat(dirPath, &dirSt) == 0 {
            let modeType = dirSt.st_mode & S_IFMT
            if !systemSymlinkRoots.contains(dirPath) && modeType == S_IFLNK {
                throw posixError(ELOOP, path: dirPath, detail: "Refusing symbolic link parent directory")
            }
            if modeType != S_IFDIR && !systemSymlinkRoots.contains(dirPath) {
                throw posixError(ENOTDIR, path: dirPath, detail: "Parent path is not a directory")
            }
        } else if errno == ENOENT {
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            if !systemSymlinkRoots.contains(dirPath) && isSymlink(atPath: dirPath) {
                throw posixError(ELOOP, path: dirPath, detail: "Refusing symbolic link parent directory")
            }
        } else {
            throw posixError(errno, path: dirPath, detail: "Failed to inspect parent directory")
        }
        return dirURL
    }

    static func writeAtomic0600(_ data: Data, toPath path: String) throws {
        let url = URL(fileURLWithPath: path)
        let dirURL = try ensureSafeParentDirectory(for: url)
        try rejectSymlinkOrNonRegularIfPresent(atPath: path)

        let tmpName = ".\(url.lastPathComponent).tmp.\(getpid()).\(UUID().uuidString)"
        let tmpPath = dirURL.appendingPathComponent(tmpName).path
        let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw posixError(errno, path: tmpPath, detail: "Failed to create temporary state file")
        }

        var fdClosed = false
        do {
            guard fchmod(fd, 0o600) == 0 else {
                throw posixError(errno, path: tmpPath, detail: "Failed to enforce 0600 permissions")
            }
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < rawBuf.count {
                    let rc = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                    if rc < 0 {
                        if errno == EINTR { continue }
                        throw posixError(errno, path: tmpPath, detail: "Failed to write state file")
                    }
                    written += rc
                }
            }
            guard fsync(fd) == 0 else {
                throw posixError(errno, path: tmpPath, detail: "Failed to sync state file")
            }
            fdClosed = true
            guard close(fd) == 0 else {
                throw posixError(errno, path: tmpPath, detail: "Failed to close temporary state file")
            }
            try rejectSymlinkOrNonRegularIfPresent(atPath: path)
            guard rename(tmpPath, path) == 0 else {
                throw posixError(errno, path: path, detail: "Failed to atomically replace state file")
            }
        } catch {
            if !fdClosed { _ = close(fd) }
            _ = unlink(tmpPath)
            throw error
        }
    }

    static func readRegularNoFollow(atPath path: String) throws -> Data? {
        if isSymlink(atPath: path) {
            throw posixError(ELOOP, path: path, detail: "Refusing symbolic link state file")
        }
        var lst = stat()
        if lstat(path, &lst) != 0 {
            if errno == ENOENT { return nil }
            throw posixError(errno, path: path, detail: "Failed to inspect state file")
        }
        let fileType = lst.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw posixError(ELOOP, path: path, detail: "Refusing symbolic link state file")
        }
        guard fileType == S_IFREG else {
            throw posixError(EINVAL, path: path, detail: "Refusing non-regular state file")
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw posixError(errno, path: path, detail: "Failed to open state file")
        }
        defer { _ = close(fd) }

        var fst = stat()
        guard fstat(fd, &fst) == 0, (fst.st_mode & S_IFMT) == S_IFREG else {
            throw posixError(EINVAL, path: path, detail: "Refusing non-regular open descriptor")
        }

        var result = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = chunk.withUnsafeMutableBytes { buf in
                Darwin.read(fd, buf.baseAddress!, buf.count)
            }
            if n > 0 {
                result.append(chunk, count: n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw posixError(errno, path: path, detail: "Failed to read state file")
            }
        }
        return result
    }
}

public protocol ConfigStoreProtocol {
    func load() -> AppConfig
    func save(_ config: AppConfig) throws
}

public final class FileConfigStore: ConfigStoreProtocol {
    private let path: String

    public init(path: String = AppConstants.configPath) {
        self.path = path
    }

    public func load() -> AppConfig {
        guard let data = try? PrivateStateFileIO.readRegularNoFollow(atPath: path),
              let cfg = try? JSONDecoder().decode(AppConfig.self, from: data),
              cfg.isValid else {
            return AppConfig()
        }
        return cfg
    }

    public func save(_ config: AppConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try PrivateStateFileIO.writeAtomic0600(data, toPath: path)
    }
}

public struct UpgradeHandoffState: Codable, Equatable {
    public var bootUUID: String
    public var blockRequested: Bool
    public var uptimeDeadline: Double
    public var controlMode: ControlMode?
    public var cyclePhase: CyclePhase?
    public var normalCeilingEnabled: Bool?
    public var controlOff: Bool?

    public init(
        bootUUID: String,
        blockRequested: Bool,
        uptimeDeadline: Double,
        controlMode: ControlMode? = nil,
        cyclePhase: CyclePhase? = nil,
        normalCeilingEnabled: Bool? = nil,
        controlOff: Bool? = nil
    ) {
        self.bootUUID = bootUUID
        self.blockRequested = blockRequested
        self.uptimeDeadline = uptimeDeadline
        self.controlMode = controlMode
        self.cyclePhase = cyclePhase
        self.normalCeilingEnabled = normalCeilingEnabled
        self.controlOff = controlOff
    }
}

public protocol HandoffStoreProtocol {
    func write(_ state: UpgradeHandoffState) throws
    func consume() -> (state: UpgradeHandoffState?, hadCorruptFile: Bool)
    func clear()
}

public final class FileHandoffStore: HandoffStoreProtocol {
    private let path: String

    public init(path: String = AppConstants.handoffStatePath) {
        self.path = path
    }

    public func write(_ state: UpgradeHandoffState) throws {
        let data = try JSONEncoder().encode(state)
        try PrivateStateFileIO.writeAtomic0600(data, toPath: path)
    }

    public func consume() -> (state: UpgradeHandoffState?, hadCorruptFile: Bool) {
        var lst = stat()
        guard lstat(path, &lst) == 0 else {
            return (nil, false)
        }
        defer { _ = unlink(path) }
        guard let data = try? PrivateStateFileIO.readRegularNoFollow(atPath: path),
              let state = try? JSONDecoder().decode(UpgradeHandoffState.self, from: data) else {
            return (nil, true)
        }
        return (state, false)
    }

    public func clear() {
        _ = unlink(path)
    }
}

public struct RuntimeState: Codable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var controlMode: ControlMode
    public var cyclePhase: CyclePhase
    public var pendingRestore: Bool
    public var pendingRestoreReleaseSleepGuard: Bool
    public var sleepGuardPausedByExternalClear: Bool
    public var normalCeilingEnabled: Bool
    public var controlOff: Bool
    public var cycleTransition: String?
    public var autoRestoredReason: String?
    public var autoRestoredAtPercent: Int?
    public var autoRestoredAtISO: String?
    public var updatedAtISO: String

    public init(
        version: Int = RuntimeState.currentVersion,
        controlMode: ControlMode = .normal,
        cyclePhase: CyclePhase = .idle,
        pendingRestore: Bool = false,
        pendingRestoreReleaseSleepGuard: Bool = false,
        sleepGuardPausedByExternalClear: Bool = false,
        normalCeilingEnabled: Bool = true,
        controlOff: Bool = false,
        cycleTransition: String? = nil,
        autoRestoredReason: String? = nil,
        autoRestoredAtPercent: Int? = nil,
        autoRestoredAtISO: String? = nil,
        updatedAtISO: String = ""
    ) {
        self.version = version
        self.controlMode = controlMode
        self.cyclePhase = cyclePhase
        self.pendingRestore = pendingRestore
        self.pendingRestoreReleaseSleepGuard = pendingRestoreReleaseSleepGuard
        self.sleepGuardPausedByExternalClear = sleepGuardPausedByExternalClear
        self.normalCeilingEnabled = normalCeilingEnabled
        self.controlOff = controlOff
        self.cycleTransition = cycleTransition
        self.autoRestoredReason = autoRestoredReason
        self.autoRestoredAtPercent = autoRestoredAtPercent
        self.autoRestoredAtISO = autoRestoredAtISO
        self.updatedAtISO = updatedAtISO
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decode(Int.self, forKey: .version)
        self.controlMode = try c.decode(ControlMode.self, forKey: .controlMode)
        self.cyclePhase = try c.decode(CyclePhase.self, forKey: .cyclePhase)
        self.pendingRestore = try c.decode(Bool.self, forKey: .pendingRestore)
        self.pendingRestoreReleaseSleepGuard = try c.decodeIfPresent(Bool.self, forKey: .pendingRestoreReleaseSleepGuard) ?? false
        self.normalCeilingEnabled = try c.decodeIfPresent(Bool.self, forKey: .normalCeilingEnabled) ?? true
        self.controlOff = try c.decodeIfPresent(Bool.self, forKey: .controlOff) ?? false
        self.cycleTransition = try c.decodeIfPresent(String.self, forKey: .cycleTransition)
        self.autoRestoredReason = try c.decodeIfPresent(String.self, forKey: .autoRestoredReason)
        self.autoRestoredAtPercent = try c.decodeIfPresent(Int.self, forKey: .autoRestoredAtPercent)
        self.autoRestoredAtISO = try c.decodeIfPresent(String.self, forKey: .autoRestoredAtISO)
        self.sleepGuardPausedByExternalClear = try c.decodeIfPresent(Bool.self, forKey: .sleepGuardPausedByExternalClear)
            ?? (self.autoRestoredReason == "external_sleep_restored")
        self.updatedAtISO = try c.decode(String.self, forKey: .updatedAtISO)
    }

    public var isValidCombination: Bool {
        guard version == Self.currentVersion else { return false }
        switch controlMode {
        case .normal:
            return cyclePhase == .idle
        case .managed:
            return cyclePhase == .discharging || cyclePhase == .recharging || cyclePhase == .holding
        }
    }
}

public enum RuntimeStateLoadResult: Equatable {
    case missing
    case loaded(RuntimeState)
    case corrupt
}

public protocol RuntimeStateStoreProtocol {
    func load() -> RuntimeStateLoadResult
    func save(_ state: RuntimeState) throws
    func clear()
}

public final class FileRuntimeStateStore: RuntimeStateStoreProtocol {
    private let path: String

    public init(path: String = AppConstants.runtimeStatePath) {
        self.path = path
    }

    public func load() -> RuntimeStateLoadResult {
        var lst = stat()
        if lstat(path, &lst) != 0 && errno == ENOENT {
            return .missing
        }
        guard let data = try? PrivateStateFileIO.readRegularNoFollow(atPath: path),
              let state = try? JSONDecoder().decode(RuntimeState.self, from: data),
              state.isValidCombination else {
            return .corrupt
        }
        return .loaded(state)
    }

    public func save(_ state: RuntimeState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try PrivateStateFileIO.writeAtomic0600(data, toPath: path)
    }

    public func clear() {
        _ = unlink(path)
    }
}

public final class InMemoryRuntimeStateStore: RuntimeStateStoreProtocol {
    public var stored: RuntimeState?
    public var corrupt: Bool = false
    public var failNextSave: Bool = false
    public var saveHistory: [RuntimeState] = []

    public init(stored: RuntimeState? = nil, corrupt: Bool = false) {
        self.stored = stored
        self.corrupt = corrupt
    }

    public func load() -> RuntimeStateLoadResult {
        if corrupt { return .corrupt }
        guard let s = stored else { return .missing }
        return s.isValidCombination ? .loaded(s) : .corrupt
    }

    public func save(_ state: RuntimeState) throws {
        if failNextSave {
            failNextSave = false
            throw NSError(domain: "InMemoryRuntimeStateStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Simulated runtime state save failure"])
        }
        corrupt = false
        stored = state
        saveHistory.append(state)
    }

    public func clear() {
        stored = nil
        corrupt = false
    }
}

public enum ReconcileOutcome: Equatable {
    case idle
    case holdingBlock
    case standbyUnplugged
    case reappliedBlock
    case restoredPending
    case autoRestoredLowBattery(percent: Int)
    case autoRestoredUnknownBattery
    case autoRestoredThermalSafety
    case autoRestoredExternalSleep
    case autoRestoredSleepGuardFailed(String)
    case chargingToCeiling
    case holdingCeilingPassthrough
    case holdingCeilingFull
    case resumedCeilingCharge
    case cycledToDischarge(percent: Int)
    case normalCeilingHoldingPassthrough
    case normalCeilingSailingBlock
    case normalCeilingResumedCharge
    case normalCeilingSafetyRestored
    case hardwareError(String)
}

public enum ControllerError: Error, LocalizedError, Equatable {
    case batteryUnknown
    case batteryBelowFloor(current: Int, floor: Int)
    case batteryAtOrAboveCeiling(current: Int, ceiling: Int)
    case invalidBatteryRange(min: Int, max: Int)
    case invalidNormalMaxPercent(Int)
    case staleStateRevision(expected: UInt64, actual: UInt64)
    case instanceMismatch
    case lifecycleFrozen
    case pendingRestoreInProgress
    case restoreVerificationFailed(String)
    case thermalLockout

    public var errorCode: String {
        switch self {
        case .batteryUnknown:
            return IPCErrorCode.batteryUnknown
        case .batteryBelowFloor:
            return IPCErrorCode.batteryBelowFloor
        case .batteryAtOrAboveCeiling:
            return IPCErrorCode.batteryAtOrAboveCeiling
        case .invalidBatteryRange:
            return IPCErrorCode.invalidBatteryRange
        case .invalidNormalMaxPercent:
            return IPCErrorCode.invalidNormalMaxPercent
        case .staleStateRevision:
            return IPCErrorCode.staleStateRevision
        case .instanceMismatch:
            return IPCErrorCode.instanceMismatch
        case .lifecycleFrozen:
            return IPCErrorCode.lifecycleFrozen
        case .pendingRestoreInProgress:
            return IPCErrorCode.pendingRestoreInProgress
        case .restoreVerificationFailed:
            return IPCErrorCode.restoreVerificationFailed
        case .thermalLockout:
            return IPCErrorCode.thermalLockout
        }
    }

    public var errorDescription: String? {
        switch self {
        case .batteryUnknown:
            return "Battery percentage is unreadable; operation blocked for hardware safety."
        case .batteryBelowFloor(let current, let floor):
            return "Battery level (\(current)%) is at or below the minimum safety floor (\(floor)%); discharge blocked."
        case .batteryAtOrAboveCeiling(let current, let ceiling):
            return "Battery level (\(current)%) is already at or above the target upper limit (\(ceiling)%)."
        case .invalidBatteryRange(let minVal, let maxVal):
            return "Invalid battery range (\(minVal)%–\(maxVal)%): min must be 10–80%, max 30–100%, and (max - min) >= 20%."
        case .invalidNormalMaxPercent(let val):
            return "Invalid normal charge limit (\(val)%): expected 50–100% (100% disables limit)."
        case .staleStateRevision(let expected, let actual):
            return "State changed concurrently (client rev \(expected) != server rev \(actual)); refresh and retry."
        case .instanceMismatch:
            return "Daemon instance changed; refresh status and retry."
        case .lifecycleFrozen:
            return "Daemon is performing an upgrade or stop transition and is temporarily frozen."
        case .pendingRestoreInProgress:
            return "Waiting for hardware read-back confirmation of AC restoration; retry shortly."
        case .restoreVerificationFailed(let msg):
            return "Failed to verify normal AC or sleep restoration: \(msg)"
        case .thermalLockout:
            return "Thermal safety lockout active: battery temperature must cool to <= 41°C with valid sensor readings."
        }
    }
}

public func makeIPCErrorResponse(
    error: Error,
    handshake: DaemonHandshake?,
    status: PowerStatus?
) -> IPCResponse {
    let code: String
    if let ce = error as? ControllerError {
        code = ce.errorCode
    } else if let he = error as? HardwarePowerError {
        code = he.errorCode
    } else if let se = error as? SleepGuardError {
        code = se.errorCode
    } else if let ie = error as? IPCError {
        code = ie.errorCode
    } else {
        code = IPCErrorCode.invalidRequest
    }
    return IPCResponse(
        ok: false,
        errorCode: code,
        error: error.localizedDescription,
        handshake: handshake,
        status: status
    )
}

public struct PollSchedule: Equatable {
    public let intervalSeconds: Double
    public let leewaySeconds: Double

    public init(intervalSeconds: Double, leewaySeconds: Double) {
        self.intervalSeconds = intervalSeconds
        self.leewaySeconds = leewaySeconds
    }
}

public final class DischargeController {
    public static let thermalCutoffTempC: Double = 45.0
    public static let thermalResumeTempC: Double = 41.0
    private static let requiredConsecutiveCoolSamples: Int = 2
    private static let normalChieCooldownSeconds: TimeInterval = 60.0
    private static let normalHardSafetyFloorPercent: Int = 15

    private let hardware: HardwarePowerBackend
    private let sleepGuard: SleepGuardProtocol
    private let configStore: ConfigStoreProtocol
    private let handoffStore: HandoffStoreProtocol
    private let runtimeStateStore: RuntimeStateStoreProtocol
    private let lock = NSLock()
    private let nowProvider: () -> Date
    private let uptimeProvider: () -> TimeInterval
    private let thermalStateProvider: () -> ProcessInfo.ThermalState
    private let statusCacheTTL: TimeInterval
    private let isoFormatter = ISO8601DateFormatter()

    // Separate lightweight reader lock so "status" IPC never blocks behind pmset or hardware sweeps.
    private let statusLock = NSLock()
    private var cachedStatus: PowerStatus? = nil
    private var cachedStatusUptime: TimeInterval = -Double.infinity
    private var cachedStatusValid: Bool = false
    private var cacheGeneration: UInt64 = 0

    public let instanceId: String
    public let daemonBuildId: String
    public let daemonSourceHash: String

    private var config: AppConfig
    private var stateRev: UInt64 = 1
    private var controlMode: ControlMode = .normal
    private var cyclePhase: CyclePhase = .idle
    private var pendingRestore: Bool = false
    private var normalCeilingEnabled: Bool = true
    private var normalCeilingActive: Bool = false
    private var controlOff: Bool = false
    private var cycleTransition: String? = nil
    private var lastNormalChieToggleUptime: TimeInterval? = nil
    private var shuttingDown: Bool = false
    private var frozenForLifecycle: Bool = false
    private var upgradeHandoffArmed: Bool = false
    private var handoffBootUUID: String? = nil
    private var handoffUptimeDeadline: Double? = nil

    private var thermalLockoutActive: Bool = false
    private var consecutiveCoolSamples: Int = 0

    private var sleepGuardPausedByExternalClear: Bool = false
    private var externalSleepPausedAtPercent: Int?
    private var externalSleepPausedAtISO: String?
    private var pendingRestoreReleaseSleepGuard: Bool = false
    private var sleepGuardError: String?
    private var autoRestoredReason: String?
    private var autoRestoredAtPercent: Int?
    private var autoRestoredAtISO: String?

    public init(
        hardware: HardwarePowerBackend,
        sleepGuard: SleepGuardProtocol,
        configStore: ConfigStoreProtocol,
        handoffStore: HandoffStoreProtocol = FileHandoffStore(),
        runtimeStateStore: RuntimeStateStoreProtocol = FileRuntimeStateStore(),
        daemonBuildId: String = BuildVersion.version,
        daemonSourceHash: String = BuildVersion.version,
        instanceId: String = UUID().uuidString,
        statusCacheTTL: TimeInterval = 1.5,
        nowProvider: @escaping () -> Date = { Date() },
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        thermalStateProvider: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState }
    ) {
        self.hardware = hardware
        self.sleepGuard = sleepGuard
        self.configStore = configStore
        self.handoffStore = handoffStore
        self.runtimeStateStore = runtimeStateStore
        self.daemonBuildId = daemonBuildId
        self.daemonSourceHash = daemonSourceHash
        self.instanceId = instanceId
        self.statusCacheTTL = statusCacheTTL
        self.nowProvider = nowProvider
        self.uptimeProvider = uptimeProvider
        self.thermalStateProvider = thermalStateProvider
        let loaded = configStore.load()
        self.config = loaded.isValid ? loaded : AppConfig()
        self.normalCeilingEnabled = (self.config.normalMaxBatteryPercent < 100)
    }

    public func handshake() -> DaemonHandshake {
        return DaemonHandshake(
            apiVersion: AppConstants.apiVersion,
            daemonBuildId: daemonBuildId,
            daemonSourceHash: daemonSourceHash,
            instanceId: instanceId,
            keepAlive: true
        )
    }

    public func invalidateStatusCache() {
        statusLock.lock()
        cachedStatusValid = false
        cacheGeneration &+= 1
        statusLock.unlock()
    }

    @discardableResult
    private func updateCachedStatus(
        _ status: PowerStatus, valid: Bool = true,
        sampledAt: TimeInterval? = nil, generation: UInt64? = nil
    ) -> Bool {
        let nowUp = uptimeProvider()
        statusLock.lock()
        defer { statusLock.unlock() }
        if let generation, generation != cacheGeneration { return false }
        if let sampledAt, !(0...min(0.25, max(0, statusCacheTTL))).contains(nowUp - sampledAt) { return false }
        cachedStatus = status
        cachedStatusUptime = sampledAt ?? nowUp
        cachedStatusValid = valid
        return true
    }

    // Adaptive timer schedule:
    // - 2.0s (0.3s leeway) when pendingRestore is active OR actively discharging within <= min + 3%
    // - 5.0s (1.0s leeway) during active discharge, active CHIE sailing, or active thermal lockout recovery
    // - 30.0s (5.0s leeway) when idle, recharging, passthrough holding, or unplugged
    public func recommendedPollSchedule() -> PollSchedule {
        let snap = status(daemonRunning: true)
        if snap.pendingRestore {
            return PollSchedule(intervalSeconds: 2.0, leewaySeconds: 0.3)
        }
        let isManagedDischargingPlugged = (snap.controlMode == .managed && snap.cyclePhase == .discharging && snap.physicallyPluggedIn)
        let isNormalChieSailing = (snap.controlMode == .normal && snap.normalCeilingActive && snap.adapterBlocked)

        if isManagedDischargingPlugged {
            if snap.batteryPercent < 0 || snap.batteryPercent <= (snap.minBatteryPercent + 3) {
                return PollSchedule(intervalSeconds: 2.0, leewaySeconds: 0.3)
            }
            return PollSchedule(intervalSeconds: 5.0, leewaySeconds: 1.0)
        }

        if isNormalChieSailing {
            if snap.batteryPercent < 0 || snap.batteryPercent <= (Self.normalHardSafetyFloorPercent + 3) {
                return PollSchedule(intervalSeconds: 2.0, leewaySeconds: 0.3)
            }
            return PollSchedule(intervalSeconds: 5.0, leewaySeconds: 1.0)
        }

        lock.lock()
        let inThermalLockout = thermalLockoutActive
        lock.unlock()
        if inThermalLockout {
            return PollSchedule(intervalSeconds: 5.0, leewaySeconds: 1.0)
        }

        return PollSchedule(intervalSeconds: 30.0, leewaySeconds: 5.0)
    }

    // Startup loads runtime_state.json + optional monotonic upgrade handoff.
    public func startup() {
        lock.lock()
        defer { lock.unlock() }

        let (handoff, hadCorruptHandoff) = handoffStore.consume()
        let loadedRuntime = runtimeStateStore.load()
        let currentBoot = hardware.currentBootUUID()
        let nowUptime = uptimeProvider()
        let telem = hardware.readTelemetry()

        let validHotUpgrade: Bool = !hadCorruptHandoff
            && handoff != nil
            && currentBoot != nil
            && handoff!.bootUUID == currentBoot!
            && nowUptime <= handoff!.uptimeDeadline

        // 1. Corrupt runtime state or corrupt handoff -> fail-safe reset to normal/idle and restore hardware.
        if loadedRuntime == .corrupt || hadCorruptHandoff {
            let reason = (loadedRuntime == .corrupt)
                ? "corrupt_runtime_state_safe_restore"
                : "corrupt_handoff_safe_restore"
            normalCeilingEnabled = false
            normalCeilingActive = false
            controlOff = true
            cycleTransition = nil
            lastNormalChieToggleUptime = nil
            enterPendingRestoreLocked(
                targetMode: .normal,
                targetPhase: .idle,
                reason: reason,
                atPercent: nil,
                preserveReason: false
            )
            bumpRevLocked()
            refreshCachedStatusLocked(telem: nil)
            return
        }

        // 2. Existing valid runtime_state.json
        if case .loaded(let saved) = loadedRuntime {
            autoRestoredReason = saved.autoRestoredReason
            autoRestoredAtPercent = saved.autoRestoredAtPercent
            autoRestoredAtISO = saved.autoRestoredAtISO
            if saved.autoRestoredReason == "thermal_safety" {
                thermalLockoutActive = true
                consecutiveCoolSamples = 0
            }
            if config.clamshellKeepAwake && (saved.sleepGuardPausedByExternalClear || saved.autoRestoredReason == "external_sleep_restored") {
                sleepGuardPausedByExternalClear = true
                if saved.autoRestoredReason == "external_sleep_restored" {
                    externalSleepPausedAtPercent = saved.autoRestoredAtPercent
                    externalSleepPausedAtISO = saved.autoRestoredAtISO
                } else if autoRestoredReason == nil {
                    autoRestoredReason = "external_sleep_restored"
                    autoRestoredAtISO = saved.updatedAtISO.isEmpty ? isoFormatter.string(from: nowProvider()) : saved.updatedAtISO
                    externalSleepPausedAtISO = autoRestoredAtISO
                }
            } else if !config.clamshellKeepAwake {
                sleepGuardPausedByExternalClear = false
                externalSleepPausedAtPercent = nil
                externalSleepPausedAtISO = nil
                if autoRestoredReason == "external_sleep_restored" {
                    autoRestoredReason = nil
                    autoRestoredAtPercent = nil
                    autoRestoredAtISO = nil
                }
            }
            normalCeilingEnabled = saved.normalCeilingEnabled && (config.normalMaxBatteryPercent < 100)
            normalCeilingActive = false
            controlOff = (saved.controlMode == .normal) ? saved.controlOff : false
            cycleTransition = (saved.controlMode == .managed) ? saved.cycleTransition : nil
            lastNormalChieToggleUptime = nil

            // Persisted pendingRestore has highest priority over phase and hot-upgrade handoff.
            if saved.pendingRestore {
                let targetMode = saved.controlMode
                let targetPhase: CyclePhase
                if targetMode == .managed && saved.cyclePhase == .discharging {
                    targetPhase = .recharging
                } else {
                    targetPhase = saved.cyclePhase
                }
                let mustReleaseSleep = saved.pendingRestoreReleaseSleepGuard
                    || shouldReleaseSleepGuardOnRestore(reason: saved.autoRestoredReason)
                enterPendingRestoreLocked(
                    targetMode: targetMode,
                    targetPhase: targetPhase,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: mustReleaseSleep
                )
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                return
            }

            switch (saved.controlMode, saved.cyclePhase) {
            case (.normal, _):
                controlMode = .normal
                cyclePhase = .idle
                normalCeilingActive = false
                if telem.adapterBlocked || !telem.adapterControlAvailable || telem.chargeInhibited || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
                    enterPendingRestoreLocked(
                        targetMode: .normal,
                        targetPhase: .idle,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: true
                    )
                } else {
                    pendingRestore = false
                    sleepGuardError = nil
                    persistRuntimeStateLocked()
                }
                if !pendingRestore {
                    if normalCeilingEnabled && config.normalMaxBatteryPercent < 100 {
                        _ = reconcileNormalLocked(bypassCooldown: true)
                    } else {
                        _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                    }
                }
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                return

            case (.managed, .discharging):
                let isHotUpgradeBlock = validHotUpgrade && (handoff!.blockRequested || handoff!.cyclePhase == .discharging)
                resumeDischargingOnStartupLocked(telem: telem, isColdBoot: !isHotUpgradeBlock)
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                return

            case (.managed, .recharging):
                controlMode = .managed
                cyclePhase = .recharging
                if telem.adapterBlocked || !telem.adapterControlAvailable || telem.chargeInhibited || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
                    enterPendingRestoreLocked(
                        targetMode: .managed,
                        targetPhase: .recharging,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: true
                    )
                } else {
                    pendingRestore = false
                    sleepGuardError = nil
                    persistRuntimeStateLocked()
                }
                if !pendingRestore {
                    _ = reconcileLocked()
                }
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                return

            case (.managed, .holding):
                controlMode = .managed
                cyclePhase = .holding
                if telem.adapterBlocked || !telem.adapterControlAvailable || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
                    enterPendingRestoreLocked(
                        targetMode: .managed,
                        targetPhase: .holding,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: true
                    )
                    bumpRevLocked()
                    refreshCachedStatusLocked(telem: nil)
                    return
                }
                pendingRestore = false
                sleepGuardError = nil
                reconcileHoldingOnStartupLocked(telem: telem)
                if !pendingRestore {
                    _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                }
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                return

            case (.managed, .idle):
                enterPendingRestoreLocked(
                    targetMode: .normal,
                    targetPhase: .idle,
                    reason: "corrupt_runtime_state_safe_restore",
                    atPercent: nil,
                    preserveReason: false
                )
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                return
            }
        }

        // 3. Missing runtime_state.json: migrate from valid same-boot upgrade_handoff.json if present.
        if validHotUpgrade, let h = handoff {
            normalCeilingEnabled = (h.normalCeilingEnabled ?? true) && (config.normalMaxBatteryPercent < 100)
            normalCeilingActive = false
            controlOff = (h.controlMode == .normal) ? (h.controlOff ?? false) : false
            cycleTransition = nil
            lastNormalChieToggleUptime = nil
            if let hm = h.controlMode {
                if hm == .managed && (h.cyclePhase == .discharging || h.blockRequested) {
                    resumeDischargingOnStartupLocked(telem: telem, isColdBoot: false)
                    bumpRevLocked()
                    refreshCachedStatusLocked(telem: nil)
                    return
                } else if hm == .managed {
                    let targetPhase: CyclePhase = (h.cyclePhase == .holding) ? .holding : .recharging
                    controlMode = .managed
                    cyclePhase = targetPhase
                    if telem.adapterBlocked || !telem.adapterControlAvailable || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
                        enterPendingRestoreLocked(
                            targetMode: .managed,
                            targetPhase: targetPhase,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: false
                        )
                    } else if targetPhase == .holding {
                        reconcileHoldingOnStartupLocked(telem: telem)
                        if !pendingRestore {
                            _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                        }
                    } else {
                        if telem.chargeInhibited {
                            try? hardware.setChargeInhibited(false)
                        }
                        persistRuntimeStateLocked()
                        _ = reconcileLocked()
                    }
                    bumpRevLocked()
                    refreshCachedStatusLocked(telem: nil)
                    return
                } else {
                    controlMode = .normal
                    cyclePhase = .idle
                    if telem.adapterBlocked || !telem.adapterControlAvailable || telem.chargeInhibited || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
                        enterPendingRestoreLocked(
                            targetMode: .normal,
                            targetPhase: .idle,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: false
                        )
                    } else {
                        pendingRestore = false
                        sleepGuardError = nil
                        persistRuntimeStateLocked()
                    }
                    if !pendingRestore {
                        if normalCeilingEnabled && config.normalMaxBatteryPercent < 100 {
                            _ = reconcileNormalLocked(bypassCooldown: true)
                        } else {
                            _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                        }
                    }
                    bumpRevLocked()
                    refreshCachedStatusLocked(telem: nil)
                    return
                }
            } else if h.blockRequested {
                resumeDischargingOnStartupLocked(telem: telem, isColdBoot: false)
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                return
            }
        }

        // 4. Fresh install / post-uninstall / legacy cold boot safe default.
        controlMode = .normal
        cyclePhase = .idle
        normalCeilingEnabled = (config.normalMaxBatteryPercent < 100)
        normalCeilingActive = false
        controlOff = false
        cycleTransition = nil
        lastNormalChieToggleUptime = nil
        if telem.adapterBlocked || !telem.adapterControlAvailable || telem.chargeInhibited || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
            enterPendingRestoreLocked(
                targetMode: .normal,
                targetPhase: .idle,
                reason: nil,
                atPercent: nil,
                preserveReason: false
            )
        } else {
            pendingRestore = false
            sleepGuardError = nil
        }
        if !pendingRestore {
            if normalCeilingEnabled && config.normalMaxBatteryPercent < 100 {
                _ = reconcileNormalLocked(bypassCooldown: true)
            } else {
                _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
            }
        }
        bumpRevLocked()
        refreshCachedStatusLocked(telem: nil)
    }

    public func status(daemonRunning: Bool = true) -> PowerStatus {
        let nowUp = uptimeProvider()
        statusLock.lock()
        let hit: PowerStatus?
        if cachedStatusValid,
           let cached = cachedStatus,
           cached.daemonRunning == daemonRunning,
           (nowUp - cachedStatusUptime) <= statusCacheTTL {
            hit = cached
        } else {
            hit = nil
        }
        let fallbackWhileBusy = cachedStatus
        statusLock.unlock()

        if let hit = hit {
            return hit
        }

        // Non-blocking fast path when controller lock is held by an in-flight pmset / hardware operation.
        if !lock.try() {
            if var stale = fallbackWhileBusy {
                stale.daemonRunning = daemonRunning
                return stale
            }
            lock.lock()
        }
        defer { lock.unlock() }

        let built = buildStatusLocked(daemonRunning: daemonRunning)
        updateCachedStatus(built, valid: true)
        return built
    }

    public func setMode(
        _ mode: ControlMode,
        overrideMinPercent: Int? = nil,
        overrideMaxPercent: Int? = nil,
        overrideNormalMaxPercent: Int? = nil,
        overrideNormalCeilingEnabled: Bool? = nil,
        overrideClamshell: Bool? = nil,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil
    ) throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }
        let st = try setModeLocked(
            mode,
            overrideMinPercent: overrideMinPercent,
            overrideMaxPercent: overrideMaxPercent,
            overrideNormalMaxPercent: overrideNormalMaxPercent,
            overrideNormalCeilingEnabled: overrideNormalCeilingEnabled,
            overrideClamshell: overrideClamshell,
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )
        updateCachedStatus(st, valid: true)
        return st
    }

    public func forceDischarge(
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil
    ) throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }

        checkHandoffExpiryLocked()
        if shuttingDown || frozenForLifecycle {
            throw ControllerError.lifecycleFrozen
        }
        if pendingRestore {
            throw ControllerError.pendingRestoreInProgress
        }
        try validateOptimisticConcurrencyLocked(
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )

        let telem = hardware.readTelemetry()
        guard telem.adapterControlAvailable else {
            throw HardwarePowerError.adapterControlUnsupported
        }
        guard telem.batteryPercent >= 0 else {
            throw ControllerError.batteryUnknown
        }
        guard telem.batteryPercent > config.minBatteryPercent else {
            throw ControllerError.batteryBelowFloor(
                current: telem.batteryPercent,
                floor: config.minBatteryPercent
            )
        }
        guard evaluateAndCheckThermalSafeForEntryLocked(telem: telem) else {
            throw ControllerError.thermalLockout
        }

        try enterDischargingLocked(telem: telem, transition: "manual_discharge")
        let st = buildStatusLocked(daemonRunning: true)
        updateCachedStatus(st, valid: true)
        return st
    }

    public func forceRecharge(
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil
    ) throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }

        checkHandoffExpiryLocked()
        if shuttingDown || frozenForLifecycle {
            throw ControllerError.lifecycleFrozen
        }
        if pendingRestore {
            throw ControllerError.pendingRestoreInProgress
        }
        try validateOptimisticConcurrencyLocked(
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )

        let telem = hardware.readTelemetry()
        guard telem.batteryPercent >= 0 else {
            throw ControllerError.batteryUnknown
        }
        guard telem.batteryPercent < config.maxBatteryPercent else {
            throw ControllerError.batteryAtOrAboveCeiling(
                current: telem.batteryPercent,
                ceiling: config.maxBatteryPercent
            )
        }

        let needsRestore = telem.adapterBlocked
            || !telem.adapterControlAvailable
            || telem.chargeInhibited
            || (!config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot))

        controlMode = .managed
        cyclePhase = .recharging
        normalCeilingActive = false
        controlOff = false
        clearAutoRestoreRecordLocked()
        cycleTransition = "manual_recharge"

        if needsRestore {
            pendingRestore = true
            pendingRestoreReleaseSleepGuard = !config.clamshellKeepAwake
            persistRuntimeStateLocked()
            let (ok, err) = attemptFullHardwareRestoreLocked(releaseSleepGuard: pendingRestoreReleaseSleepGuard)
            if ok {
                pendingRestore = false
                pendingRestoreReleaseSleepGuard = false
                persistRuntimeStateLocked()
                _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                bumpRevLocked()
                let st = buildStatusLocked(daemonRunning: true)
                updateCachedStatus(st, valid: true)
                return st
            } else {
                bumpRevLocked()
                refreshCachedStatusLocked(telem: nil)
                throw err ?? HardwarePowerError.smcReadbackMismatch(expectedBlocked: false)
            }
        } else {
            pendingRestore = false
            pendingRestoreReleaseSleepGuard = false
            persistRuntimeStateLocked()
            _ = reconcileAlwaysOnSleepGuardLocked(telem: telem)
            bumpRevLocked()
            let st = buildStatusLocked(daemonRunning: true)
            updateCachedStatus(st, valid: true)
            return st
        }
    }

    public func setEnabled(
        _ enabled: Bool,
        overrideMinPercent: Int? = nil,
        overrideMaxPercent: Int? = nil,
        overrideClamshell: Bool? = nil,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil
    ) throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }
        let st = try setEnabledLocked(
            enabled,
            overrideMinPercent: overrideMinPercent,
            overrideMaxPercent: overrideMaxPercent,
            overrideClamshell: overrideClamshell,
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )
        updateCachedStatus(st, valid: true)
        return st
    }

    public func toggle(expectedInstanceId: String? = nil, expectedStateRev: UInt64? = nil) throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }
        checkHandoffExpiryLocked()
        let currentlyActive = (controlMode == .managed)
        let target = !currentlyActive
        let st = try setEnabledLocked(
            target,
            overrideMinPercent: nil,
            overrideMaxPercent: nil,
            overrideClamshell: nil,
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )
        updateCachedStatus(st, valid: true)
        return st
    }

    public func updateConfig(
        minBatteryPercent: Int? = nil,
        maxBatteryPercent: Int? = nil,
        normalMaxBatteryPercent: Int? = nil,
        normalCeilingEnabled: Bool? = nil,
        clamshellKeepAwake: Bool? = nil,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil
    ) throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }

        checkHandoffExpiryLocked()
        if shuttingDown || frozenForLifecycle {
            throw ControllerError.lifecycleFrozen
        }
        try validateOptimisticConcurrencyLocked(
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )

        var candidate = config
        if let minP = minBatteryPercent {
            candidate.minBatteryPercent = minP
        }
        if let maxP = maxBatteryPercent {
            candidate.maxBatteryPercent = maxP
        }
        if let normalMaxP = normalMaxBatteryPercent {
            candidate.normalMaxBatteryPercent = normalMaxP
        }
        if let clamshell = clamshellKeepAwake {
            candidate.clamshellKeepAwake = clamshell
        }

        guard AppConfig.isValidRange(min: candidate.minBatteryPercent, max: candidate.maxBatteryPercent) else {
            throw ControllerError.invalidBatteryRange(
                min: candidate.minBatteryPercent,
                max: candidate.maxBatteryPercent
            )
        }
        guard AppConfig.isValidNormalMaxPercent(candidate.normalMaxBatteryPercent) else {
            throw ControllerError.invalidNormalMaxPercent(candidate.normalMaxBatteryPercent)
        }

        let oldMax = config.maxBatteryPercent
        let oldNormalMax = config.normalMaxBatteryPercent

        let targetNormalCeilingEnabled: Bool
        if candidate.normalMaxBatteryPercent >= 100 {
            targetNormalCeilingEnabled = false
        } else if let explicitEnabled = normalCeilingEnabled {
            targetNormalCeilingEnabled = explicitEnabled
        } else if normalMaxBatteryPercent != nil {
            targetNormalCeilingEnabled = true
        } else {
            targetNormalCeilingEnabled = self.normalCeilingEnabled
        }

        // Validate & persist BEFORE mutating in-memory config (atomic rollback on save error).
        if candidate != config {
            try configStore.save(candidate)
            config = candidate
        }
        if let clamshell = clamshellKeepAwake {
            clearExternalSleepPauseLocked(explicitEnable: clamshell)
            if !clamshell && pendingRestore && !pendingRestoreReleaseSleepGuard {
                pendingRestoreReleaseSleepGuard = true
                persistRuntimeStateLocked()
            }
        }
        let normalEnabledChanged = (self.normalCeilingEnabled != targetNormalCeilingEnabled)
        if normalMaxBatteryPercent != nil || normalCeilingEnabled != nil {
            self.controlOff = false
        }
        if normalEnabledChanged {
            self.normalCeilingEnabled = targetNormalCeilingEnabled
            if !targetNormalCeilingEnabled {
                self.normalCeilingActive = false
                self.lastNormalChieToggleUptime = nil
            }
            persistRuntimeStateLocked()
        } else if normalMaxBatteryPercent != nil || normalCeilingEnabled != nil {
            persistRuntimeStateLocked()
        }
        bumpRevLocked()

        // Immediate phase reconciliation when raising max above current battery while holding.
        if !pendingRestore && controlMode == .managed && cyclePhase == .holding {
            let telem = hardware.readTelemetry()
            let raisedMaxAboveBattery = (config.maxBatteryPercent > oldMax)
                && (telem.batteryPercent >= 0 && telem.batteryPercent < config.maxBatteryPercent)
            if raisedMaxAboveBattery {
                if telem.chargeInhibited {
                    do {
                        try hardware.setChargeInhibited(false)
                    } catch {
                        enterPendingRestoreLocked(
                            targetMode: .managed,
                            targetPhase: .recharging,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: true
                        )
                        bumpRevLocked()
                        let st = buildStatusLocked(daemonRunning: true)
                        updateCachedStatus(st, valid: true)
                        return st
                    }
                }
                cyclePhase = .recharging
                cycleTransition = nil
                persistRuntimeStateLocked()
                bumpRevLocked()
            } else if config.maxBatteryPercent >= 100 && telem.chargeInhibited {
                do {
                    try hardware.setChargeInhibited(false)
                } catch {
                    enterPendingRestoreLocked(
                        targetMode: .managed,
                        targetPhase: .holding,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: true
                    )
                    bumpRevLocked()
                    let st = buildStatusLocked(daemonRunning: true)
                    updateCachedStatus(st, valid: true)
                    return st
                }
            }
        }

        if !pendingRestore && controlMode == .normal {
            let telem = hardware.readTelemetry()
            if self.normalCeilingActive
                && config.normalMaxBatteryPercent > oldNormalMax
                && telem.batteryPercent >= 0
                && telem.batteryPercent < config.normalMaxBatteryPercent {
                self.normalCeilingActive = false
            }
            _ = reconcileNormalLocked(bypassCooldown: true)
            let st = buildStatusLocked(daemonRunning: true)
            updateCachedStatus(st, valid: true)
            return st
        }

        _ = reconcileLocked()
        let st = buildStatusLocked(daemonRunning: true)
        updateCachedStatus(st, valid: true)
        return st
    }

    // Root-only timed handoff for zero-flicker daemon upgrade using monotonic uptime.
    public func prepareForUpgrade(ttlSeconds: Int = 30) throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }

        if shuttingDown {
            throw ControllerError.lifecycleFrozen
        }
        let clampedTTL = max(5, min(ttlSeconds, 60))
        guard let bootUUID = hardware.currentBootUUID() else {
            throw ControllerError.restoreVerificationFailed("Unable to read kern.bootsessionuuid")
        }

        let preserveBlock = (controlMode == .managed && cyclePhase == .discharging && !pendingRestore)
        let preserveSleepGuard = (config.clamshellKeepAwake && sleepGuard.isHeld && !pendingRestore)
        let deadline = uptimeProvider() + Double(clampedTTL)
        let state = UpgradeHandoffState(
            bootUUID: bootUUID,
            blockRequested: preserveBlock,
            uptimeDeadline: deadline,
            controlMode: controlMode,
            cyclePhase: cyclePhase,
            normalCeilingEnabled: normalCeilingEnabled,
            controlOff: controlOff
        )
        persistRuntimeStateLocked()
        try handoffStore.write(state)
        frozenForLifecycle = true
        upgradeHandoffArmed = preserveBlock || preserveSleepGuard
        handoffBootUUID = bootUUID
        handoffUptimeDeadline = deadline
        bumpRevLocked()
        let st = buildStatusLocked(daemonRunning: true)
        updateCachedStatus(st, valid: true)
        return st
    }

    public func cancelUpgradeHandoff() {
        lock.lock()
        defer { lock.unlock() }
        guard !shuttingDown else { return }
        frozenForLifecycle = false
        upgradeHandoffArmed = false
        handoffBootUUID = nil
        handoffUptimeDeadline = nil
        handoffStore.clear()
        bumpRevLocked()
        refreshCachedStatusLocked(telem: nil)
    }

    // Root-only strict restore before uninstall/bootout. Persists normal/disabled state and verifies hardware + SleepGuard.
    public func restoreAndStop() throws -> PowerStatus {
        lock.lock()
        defer { lock.unlock() }

        shuttingDown = true
        frozenForLifecycle = true
        upgradeHandoffArmed = false
        handoffBootUUID = nil
        handoffUptimeDeadline = nil
        controlMode = .normal
        cyclePhase = .idle
        normalCeilingEnabled = false
        normalCeilingActive = false
        controlOff = true
        lastNormalChieToggleUptime = nil
        sleepGuardPausedByExternalClear = false
        externalSleepPausedAtPercent = nil
        externalSleepPausedAtISO = nil
        clearAutoRestoreRecordLocked()
        handoffStore.clear()

        pendingRestore = true
        pendingRestoreReleaseSleepGuard = true
        persistRuntimeStateLocked()

        let (ok, err) = attemptFullHardwareRestoreLocked(releaseSleepGuard: true)
        if !ok {
            bumpRevLocked()
            refreshCachedStatusLocked(telem: nil)
            throw ControllerError.restoreVerificationFailed(
                err?.localizedDescription ?? "Hardware or sleep read-back did not confirm restoration"
            )
        }

        pendingRestore = false
        pendingRestoreReleaseSleepGuard = false
        sleepGuardError = nil
        persistRuntimeStateLocked()
        bumpRevLocked()
        let st = buildStatusLocked(daemonRunning: true)
        updateCachedStatus(st, valid: true)
        return st
    }

    @discardableResult
    public func reconcileTick() -> ReconcileOutcome {
        lock.lock()
        defer { lock.unlock() }
        // The safety decision always uses fresh telemetry. Only reuse this very
        // tick's read for presentation, never for a write, read-back or next tick.
        statusLock.lock()
        let generation = cacheGeneration
        statusLock.unlock()
        let started = uptimeProvider()
        var sample: PowerTelemetry?
        let outcome = reconcileLocked(onStableSample: { sample = $0 })
        if let sample, sample.smcAvailable, sample.adapterControlAvailable,
           sample.batteryPercent >= 0, sample.batteryTempValid, !sample.batteryTempFault,
           !pendingRestore, !thermalLockoutActive, !shuttingDown, !frozenForLifecycle {
            let status = buildStatusWithTelemetryLocked(daemonRunning: true, telem: sample)
            if updateCachedStatus(status, sampledAt: started, generation: generation) { return outcome }
        }
        refreshCachedStatusLocked(telem: nil)
        return outcome
    }

    public func shutdown() {
        lock.lock()
        defer { lock.unlock() }

        checkHandoffExpiryLocked()
        shuttingDown = true
        normalCeilingActive = false

        let sameBoot = (handoffBootUUID != nil && hardware.currentBootUUID() == handoffBootUUID)
        if upgradeHandoffArmed && sameBoot && !pendingRestore {
            persistRuntimeStateLocked()
            invalidateStatusCache()
            return
        }

        handoffStore.clear()
        upgradeHandoffArmed = false
        handoffBootUUID = nil
        handoffUptimeDeadline = nil

        let pre = hardware.readTelemetry()
        let needsRestore = pre.adapterBlocked
            || !pre.adapterControlAvailable
            || pre.chargeInhibited
            || sleepGuard.isHeld
            || sleepGuard.hasPendingSnapshot
            || pendingRestore

        if needsRestore {
            pendingRestore = true
            pendingRestoreReleaseSleepGuard = true
            persistRuntimeStateLocked()
            let (ok, _) = attemptFullHardwareRestoreLocked(releaseSleepGuard: true)
            if ok {
                pendingRestore = false
                pendingRestoreReleaseSleepGuard = false
                persistRuntimeStateLocked()
            }
        } else {
            persistRuntimeStateLocked()
        }
        bumpRevLocked()
        invalidateStatusCache()
    }

    // MARK: - Thermal Safety & Hysteresis Helpers

    private func isOverTempOrThermalHazard(telem: PowerTelemetry, thermal: ProcessInfo.ThermalState) -> Bool {
        if thermal == .critical {
            return true
        }
        if telem.clamshellClosed && thermal == .serious {
            return true
        }
        if telem.batteryTempFault {
            return true
        }
        if telem.batteryTempValid, let tempC = telem.batteryTempC, tempC >= Self.thermalCutoffTempC {
            return true
        }
        return false
    }

    private func isThermalCoolAndValid(telem: PowerTelemetry, thermal: ProcessInfo.ThermalState) -> Bool {
        guard telem.batteryTempValid,
              !telem.batteryTempFault,
              let tempC = telem.batteryTempC,
              tempC <= Self.thermalResumeTempC,
              (thermal == .nominal || thermal == .fair) else {
            return false
        }
        return true
    }

    // Updates thermal lockout state machine (`45.0°C` trip / `41.0°C` 2-sample hysteresis recovery)
    // and returns true iff hardware AC-blocking / charge-inhibiting is thermally safe right now.
    private func evaluateAndCheckThermalSafeForEntryLocked(telem: PowerTelemetry) -> Bool {
        let thermal = thermalStateProvider()
        let hazard = isOverTempOrThermalHazard(telem: telem, thermal: thermal)
        let missingSensor = !telem.batteryTempValid

        if hazard {
            thermalLockoutActive = true
            consecutiveCoolSamples = 0
            return false
        }
        if missingSensor {
            consecutiveCoolSamples = 0
            return false
        }
        if thermalLockoutActive {
            if isThermalCoolAndValid(telem: telem, thermal: thermal) {
                consecutiveCoolSamples += 1
                if consecutiveCoolSamples >= Self.requiredConsecutiveCoolSamples {
                    thermalLockoutActive = false
                    return true
                }
            } else {
                consecutiveCoolSamples = 0
            }
            return false
        }
        return true
    }

    // Checks active discharge / cap-hold session for thermal emergency cutoff (or missing sensor fail-closed).
    private func shouldTriggerActiveThermalCutoffLocked(telem: PowerTelemetry) -> Bool {
        let thermal = thermalStateProvider()
        if isOverTempOrThermalHazard(telem: telem, thermal: thermal) {
            thermalLockoutActive = true
            consecutiveCoolSamples = 0
            return true
        }
        if !telem.batteryTempValid {
            thermalLockoutActive = true
            consecutiveCoolSamples = 0
            return true
        }
        if thermalLockoutActive {
            if isThermalCoolAndValid(telem: telem, thermal: thermal) {
                consecutiveCoolSamples += 1
                if consecutiveCoolSamples >= Self.requiredConsecutiveCoolSamples {
                    thermalLockoutActive = false
                    return false
                }
            } else {
                consecutiveCoolSamples = 0
            }
            return true
        }
        return false
    }

    // MARK: - Internal Helpers

    private func refreshCachedStatusLocked(telem: PowerTelemetry?) {
        let resolvedTelem = telem ?? hardware.readTelemetry()
        let st = buildStatusWithTelemetryLocked(daemonRunning: true, telem: resolvedTelem)
        updateCachedStatus(st, valid: true)
    }

    private func validateOptimisticConcurrencyLocked(
        expectedInstanceId: String?,
        expectedStateRev: UInt64?
    ) throws {
        if let expInst = expectedInstanceId, !expInst.isEmpty, expInst != instanceId {
            throw ControllerError.instanceMismatch
        }
        if let expRev = expectedStateRev, expRev != stateRev {
            throw ControllerError.staleStateRevision(expected: expRev, actual: stateRev)
        }
    }

    private func checkHandoffExpiryLocked() {
        guard !shuttingDown, frozenForLifecycle, let deadline = handoffUptimeDeadline else {
            return
        }
        if uptimeProvider() > deadline {
            frozenForLifecycle = false
            upgradeHandoffArmed = false
            handoffBootUUID = nil
            handoffUptimeDeadline = nil
            handoffStore.clear()
            bumpRevLocked()
        }
    }

    private func recordExternalSleepPauseLocked(atPercent: Int?) {
        sleepGuardPausedByExternalClear = true
        sleepGuardError = nil
        if externalSleepPausedAtISO == nil {
            externalSleepPausedAtPercent = atPercent
            externalSleepPausedAtISO = isoFormatter.string(from: nowProvider())
        }
        autoRestoredReason = "external_sleep_restored"
        autoRestoredAtPercent = externalSleepPausedAtPercent ?? atPercent
        autoRestoredAtISO = externalSleepPausedAtISO ?? isoFormatter.string(from: nowProvider())
    }

    private func clearAutoRestoreRecordLocked() {
        cycleTransition = nil
        if config.clamshellKeepAwake && sleepGuardPausedByExternalClear {
            autoRestoredReason = "external_sleep_restored"
            autoRestoredAtPercent = externalSleepPausedAtPercent ?? autoRestoredAtPercent
            autoRestoredAtISO = externalSleepPausedAtISO ?? autoRestoredAtISO ?? isoFormatter.string(from: nowProvider())
        } else {
            autoRestoredReason = nil
            autoRestoredAtPercent = nil
            autoRestoredAtISO = nil
        }
    }

    private func clearExternalSleepPauseLocked(explicitEnable: Bool) {
        let wasPaused = sleepGuardPausedByExternalClear
        sleepGuardPausedByExternalClear = false
        externalSleepPausedAtPercent = nil
        externalSleepPausedAtISO = nil
        if autoRestoredReason == "external_sleep_restored" || (explicitEnable && autoRestoredReason == "sleep_guard_failed") {
            clearAutoRestoreRecordLocked()
            sleepGuardError = nil
            persistRuntimeStateLocked()
        } else if wasPaused {
            persistRuntimeStateLocked()
        }
    }

    private func persistRuntimeStateLocked() {
        let state = RuntimeState(
            version: RuntimeState.currentVersion,
            controlMode: controlMode,
            cyclePhase: cyclePhase,
            pendingRestore: pendingRestore,
            pendingRestoreReleaseSleepGuard: pendingRestore && pendingRestoreReleaseSleepGuard,
            sleepGuardPausedByExternalClear: config.clamshellKeepAwake && sleepGuardPausedByExternalClear,
            normalCeilingEnabled: normalCeilingEnabled,
            controlOff: controlOff,
            cycleTransition: cycleTransition,
            autoRestoredReason: autoRestoredReason,
            autoRestoredAtPercent: autoRestoredAtPercent,
            autoRestoredAtISO: autoRestoredAtISO,
            updatedAtISO: isoFormatter.string(from: nowProvider())
        )
        try? runtimeStateStore.save(state)
        invalidateStatusCache()
    }

    private func bumpRevLocked() {
        stateRev &+= 1
        if stateRev == 0 { stateRev = 1 }
        invalidateStatusCache()
    }

    private func shouldReleaseSleepGuardOnRestore(reason: String?) -> Bool {
        if shuttingDown || !config.clamshellKeepAwake {
            return true
        }
        switch reason {
        case "thermal_safety",
             "battery_unreadable",
             "external_sleep_restored",
             "sleep_guard_failed",
             "corrupt_runtime_state_safe_restore",
             "corrupt_handoff_safe_restore":
            return true
        default:
            return false
        }
    }

    // Reconcile 24/7 clamshellKeepAwake across all power modes (plugged, unplugged, charging, discharging,
    // holding, normal, and control-off) while strictly preserving thermal/unreadable-battery fail-closed
    // cutoffs and non-clobbering external SleepDisabled coexistence.
    @discardableResult
    private func reconcileAlwaysOnSleepGuardLocked(telem: PowerTelemetry) -> ReconcileOutcome? {
        guard !shuttingDown, !frozenForLifecycle else {
            return nil
        }

        if config.clamshellKeepAwake {
            if sleepGuardPausedByExternalClear {
                return nil
            }

            if telem.batteryPercent < 0 {
                if (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot) && !telem.adapterBlocked {
                    if sleepGuard.release() {
                        sleepGuardError = nil
                        bumpRevLocked()
                    } else {
                        sleepGuardError = "System sleep restoration read-back pending; retrying"
                        return .hardwareError(sleepGuardError!)
                    }
                }
                return nil
            }

            let thermalHazard = isOverTempOrThermalHazard(telem: telem, thermal: thermalStateProvider()) || !telem.batteryTempValid
            if thermalHazard {
                thermalLockoutActive = true
                consecutiveCoolSamples = 0
            }
            if thermalLockoutActive || thermalHazard {
                if (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot) && !telem.adapterBlocked {
                    let wasOwned = sleepGuard.ownsSleepDisabled
                    if sleepGuard.release() {
                        sleepGuardError = nil
                        if wasOwned && thermalHazard && autoRestoredReason == nil {
                            autoRestoredReason = "thermal_safety"
                            autoRestoredAtPercent = telem.batteryPercent >= 0 ? telem.batteryPercent : nil
                            autoRestoredAtISO = isoFormatter.string(from: nowProvider())
                            persistRuntimeStateLocked()
                        }
                        bumpRevLocked()
                        if wasOwned && thermalHazard {
                            return .autoRestoredThermalSafety
                        }
                    } else {
                        sleepGuardError = "System sleep restoration read-back pending; retrying"
                        return .hardwareError(sleepGuardError!)
                    }
                }
                return nil
            }

            do {
                let wasHeld = sleepGuard.isHeld
                try sleepGuard.acquire()
                if sleepGuardError != nil || !wasHeld {
                    sleepGuardError = nil
                    bumpRevLocked()
                }
                return nil
            } catch SleepGuardError.externallyCleared {
                recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                let acBlockingPath = telem.adapterBlocked
                    || (normalCeilingActive && !telem.chargeInhibitAvailable)
                    || (controlMode == .managed && cyclePhase == .discharging && telem.physicallyPluggedIn)
                if acBlockingPath {
                    normalCeilingActive = false
                    let targetMode: ControlMode = (controlMode == .managed) ? .managed : .normal
                    let targetPhase: CyclePhase = (targetMode == .managed) ? .recharging : .idle
                    enterPendingRestoreLocked(
                        targetMode: targetMode,
                        targetPhase: targetPhase,
                        reason: "external_sleep_restored",
                        atPercent: telem.batteryPercent,
                        preserveReason: false,
                        releaseSleepGuard: true
                    )
                } else {
                    persistRuntimeStateLocked()
                }
                bumpRevLocked()
                return .autoRestoredExternalSleep
            } catch {
                let msg = error.localizedDescription
                sleepGuardError = msg
                let acBlockingPath = telem.adapterBlocked
                    || (normalCeilingActive && !telem.chargeInhibitAvailable)
                    || (controlMode == .managed && cyclePhase == .discharging && telem.physicallyPluggedIn)
                if acBlockingPath {
                    normalCeilingActive = false
                    let targetMode: ControlMode = (controlMode == .managed) ? .managed : .normal
                    let targetPhase: CyclePhase = (targetMode == .managed) ? .recharging : .idle
                    enterPendingRestoreLocked(
                        targetMode: targetMode,
                        targetPhase: targetPhase,
                        reason: "sleep_guard_failed",
                        atPercent: telem.batteryPercent,
                        preserveReason: false,
                        releaseSleepGuard: true
                    )
                }
                bumpRevLocked()
                return .autoRestoredSleepGuardFailed(msg)
            }
        } else {
            if (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot) && !pendingRestore {
                if sleepGuard.release() {
                    sleepGuardError = nil
                    bumpRevLocked()
                } else {
                    sleepGuardError = "System sleep restoration read-back pending; retrying"
                    return .hardwareError(sleepGuardError!)
                }
            }
            return nil
        }
    }

    // Full hardware restoration: CHIE=0x00 -> chargeInhibited=false -> verify AC readback -> optionally release SleepGuard.
    private func attemptFullHardwareRestoreLocked(releaseSleepGuard: Bool = true) -> (ok: Bool, error: Error?) {
        var acErr: Error?
        do {
            try hardware.setAdapterBlocked(false)
        } catch {
            acErr = error
        }

        var inhibitErr: Error?
        let mid = hardware.readTelemetry()
        if mid.chargeInhibited {
            do {
                try hardware.setChargeInhibited(false)
            } catch {
                inhibitErr = error
            }
        }

        let verify = hardware.readTelemetry()
        let acOK = (acErr == nil) && verify.adapterControlAvailable && !verify.adapterBlocked
        if !acOK {
            // NEVER release SleepGuard while AC restoration is unconfirmed!
            return (false, acErr ?? HardwarePowerError.smcReadbackMismatch(expectedBlocked: false))
        }

        let sleepOK: Bool
        if releaseSleepGuard {
            sleepOK = sleepGuard.release()
            if !sleepOK {
                sleepGuardError = "System sleep restoration read-back pending; retrying"
            } else {
                sleepGuardError = nil
            }
        } else {
            sleepOK = true
        }

        let inhibitOK = (inhibitErr == nil) && !verify.chargeInhibited
        if !inhibitOK {
            return (false, inhibitErr ?? HardwarePowerError.smcChargeInhibitReadbackMismatch(expectedInhibited: false))
        }
        if !sleepOK {
            return (false, ControllerError.restoreVerificationFailed("SleepDisabled read-back did not confirm restoration; snapshot preserved"))
        }
        return (true, nil)
    }

    private func enterPendingRestoreLocked(
        targetMode: ControlMode,
        targetPhase: CyclePhase,
        reason: String?,
        atPercent: Int?,
        preserveReason: Bool,
        releaseSleepGuard: Bool? = nil
    ) {
        controlMode = targetMode
        cyclePhase = targetPhase
        pendingRestore = true
        let effectiveRelease = releaseSleepGuard ?? shouldReleaseSleepGuardOnRestore(reason: reason)
        pendingRestoreReleaseSleepGuard = pendingRestoreReleaseSleepGuard || effectiveRelease
        if let reason = reason {
            if reason == "external_sleep_restored" {
                recordExternalSleepPauseLocked(atPercent: atPercent)
            } else {
                autoRestoredReason = reason
                autoRestoredAtPercent = atPercent
                autoRestoredAtISO = isoFormatter.string(from: nowProvider())
            }
        } else if !preserveReason {
            clearAutoRestoreRecordLocked()
        }

        persistRuntimeStateLocked()

        let (ok, _) = attemptFullHardwareRestoreLocked(releaseSleepGuard: pendingRestoreReleaseSleepGuard)
        if ok {
            pendingRestore = false
            pendingRestoreReleaseSleepGuard = false
            persistRuntimeStateLocked()
        }
    }

    private func resumeDischargingOnStartupLocked(telem: PowerTelemetry, isColdBoot: Bool) {
        guard telem.adapterControlAvailable && telem.batteryPercent >= 0 else {
            let reason: String? = (telem.batteryPercent < 0) ? "battery_unreadable" : nil
            enterPendingRestoreLocked(
                targetMode: .managed,
                targetPhase: .recharging,
                reason: reason,
                atPercent: nil,
                preserveReason: reason == nil
            )
            return
        }

        // Enforce thermal safety & hysteresis lockout on startup resume.
        if !evaluateAndCheckThermalSafeForEntryLocked(telem: telem) {
            thermalLockoutActive = true
            consecutiveCoolSamples = 0
            enterPendingRestoreLocked(
                targetMode: .managed,
                targetPhase: .recharging,
                reason: "thermal_safety",
                atPercent: telem.batteryPercent,
                preserveReason: false
            )
            return
        }

        // Cold boot requires explicit +2% safety margin above minBatteryPercent.
        let requiredFloor = isColdBoot ? (config.minBatteryPercent + 2) : config.minBatteryPercent
        if telem.batteryPercent <= requiredFloor {
            let hitFloor = telem.batteryPercent <= config.minBatteryPercent
            let reason = hitFloor ? "low_battery_floor" : "cold_boot_low_margin"
            let atPct = telem.batteryPercent
            if telem.adapterBlocked || telem.chargeInhibited || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: reason,
                    atPercent: atPct,
                    preserveReason: false,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
            } else {
                controlMode = .managed
                cyclePhase = .recharging
                pendingRestore = false
                sleepGuardError = nil
                autoRestoredReason = reason
                autoRestoredAtPercent = atPct
                autoRestoredAtISO = isoFormatter.string(from: nowProvider())
                persistRuntimeStateLocked()
            }
            if !pendingRestore {
                _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
            }
            return
        }

        if telem.chargeInhibited {
            do {
                try hardware.setChargeInhibited(false)
            } catch {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true
                )
                return
            }
        }

        if !telem.physicallyPluggedIn {
            if telem.adapterBlocked || (!config.clamshellKeepAwake && sleepGuard.hasPendingSnapshot) {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .discharging,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
            } else {
                controlMode = .managed
                cyclePhase = .discharging
                pendingRestore = false
                sleepGuardError = nil
                persistRuntimeStateLocked()
            }
            if !pendingRestore {
                _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
            }
            return
        }

        if config.clamshellKeepAwake {
            if sleepGuardPausedByExternalClear {
                recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: "external_sleep_restored",
                    atPercent: telem.batteryPercent,
                    preserveReason: false,
                    releaseSleepGuard: true
                )
                return
            }
            do {
                try sleepGuard.acquire()
                sleepGuardError = nil
            } catch SleepGuardError.externallyCleared {
                recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: "external_sleep_restored",
                    atPercent: telem.batteryPercent,
                    preserveReason: false,
                    releaseSleepGuard: true
                )
                return
            } catch {
                sleepGuardError = error.localizedDescription
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: "sleep_guard_failed",
                    atPercent: telem.batteryPercent,
                    preserveReason: false,
                    releaseSleepGuard: true
                )
                return
            }
        } else {
            if !sleepGuard.recoverPendingSnapshot() {
                sleepGuardError = "Pending sleep snapshot recovery unconfirmed; retrying"
            } else {
                sleepGuardError = nil
            }
        }

        if !telem.adapterBlocked {
            do {
                try hardware.setAdapterBlocked(true)
            } catch {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true
                )
                return
            }
        }

        let verify = hardware.readTelemetry()
        guard verify.adapterControlAvailable && verify.adapterBlocked else {
            enterPendingRestoreLocked(
                targetMode: .managed,
                targetPhase: .recharging,
                reason: nil,
                atPercent: nil,
                preserveReason: true
            )
            return
        }

        controlMode = .managed
        cyclePhase = .discharging
        pendingRestore = false
        persistRuntimeStateLocked()
    }

    private func reconcileHoldingOnStartupLocked(telem: PowerTelemetry) {
        if telem.batteryPercent < 0 {
            if telem.chargeInhibited {
                try? hardware.setChargeInhibited(false)
            }
            persistRuntimeStateLocked()
            return
        }

        if config.maxBatteryPercent >= 100 {
            if telem.chargeInhibited {
                try? hardware.setChargeInhibited(false)
            }
            cyclePhase = (telem.batteryPercent <= 97) ? .recharging : .holding
            persistRuntimeStateLocked()
            return
        }

        if !evaluateAndCheckThermalSafeForEntryLocked(telem: telem) {
            thermalLockoutActive = true
            consecutiveCoolSamples = 0
            enterPendingRestoreLocked(
                targetMode: .managed,
                targetPhase: .recharging,
                reason: "thermal_safety",
                atPercent: telem.batteryPercent,
                preserveReason: false
            )
            return
        }

        if telem.batteryPercent <= (config.maxBatteryPercent - 3) || telem.batteryPercent <= config.minBatteryPercent {
            if telem.chargeInhibited {
                do {
                    try hardware.setChargeInhibited(false)
                } catch {
                    enterPendingRestoreLocked(
                        targetMode: .managed,
                        targetPhase: .recharging,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: true
                    )
                    return
                }
            }
            cyclePhase = .recharging
            persistRuntimeStateLocked()
            return
        }

        if telem.chargeInhibitAvailable {
            if !telem.chargeInhibited {
                try? hardware.setChargeInhibited(true)
            }
            cyclePhase = .holding
            persistRuntimeStateLocked()
        } else if telem.smcAvailable {
            cyclePhase = .recharging
            persistRuntimeStateLocked()
            _ = reconcileLocked()
        } else {
            persistRuntimeStateLocked()
        }
    }

    private func enterDischargingLocked(telem: PowerTelemetry, transition: String? = nil) throws {
        normalCeilingActive = false
        if telem.chargeInhibited {
            do {
                try hardware.setChargeInhibited(false)
            } catch {
                let fallbackMode: ControlMode = (controlMode == .managed) ? .managed : .normal
                let fallbackPhase: CyclePhase = (fallbackMode == .managed) ? .recharging : .idle
                enterPendingRestoreLocked(
                    targetMode: fallbackMode,
                    targetPhase: fallbackPhase,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true
                )
                bumpRevLocked()
                throw error
            }
        }

        if !telem.physicallyPluggedIn {
            if telem.adapterBlocked {
                try hardware.setAdapterBlocked(false)
                let verify = hardware.readTelemetry()
                guard verify.adapterControlAvailable && !verify.adapterBlocked else {
                    enterPendingRestoreLocked(
                        targetMode: .managed,
                        targetPhase: .discharging,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: true,
                        releaseSleepGuard: !config.clamshellKeepAwake
                    )
                    bumpRevLocked()
                    throw HardwarePowerError.smcReadbackMismatch(expectedBlocked: false)
                }
            }
            controlMode = .managed
            cyclePhase = .discharging
            controlOff = false
            pendingRestore = false
            clearAutoRestoreRecordLocked()
            cycleTransition = transition
            persistRuntimeStateLocked()
            _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
            bumpRevLocked()
            return
        }

        if config.clamshellKeepAwake {
            if sleepGuardPausedByExternalClear {
                recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                if telem.adapterBlocked {
                    let fallbackMode: ControlMode = (controlMode == .managed) ? .managed : .normal
                    let fallbackPhase: CyclePhase = (fallbackMode == .managed) ? .recharging : .idle
                    enterPendingRestoreLocked(
                        targetMode: fallbackMode,
                        targetPhase: fallbackPhase,
                        reason: "external_sleep_restored",
                        atPercent: telem.batteryPercent,
                        preserveReason: false,
                        releaseSleepGuard: true
                    )
                } else {
                    persistRuntimeStateLocked()
                }
                bumpRevLocked()
                throw SleepGuardError.externallyCleared
            }
            do {
                try sleepGuard.acquire()
                sleepGuardError = nil
            } catch SleepGuardError.externallyCleared {
                recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                let fallbackMode: ControlMode = (controlMode == .managed) ? .managed : .normal
                let fallbackPhase: CyclePhase = (fallbackMode == .managed) ? .recharging : .idle
                enterPendingRestoreLocked(
                    targetMode: fallbackMode,
                    targetPhase: fallbackPhase,
                    reason: "external_sleep_restored",
                    atPercent: telem.batteryPercent,
                    preserveReason: false,
                    releaseSleepGuard: true
                )
                bumpRevLocked()
                throw SleepGuardError.externallyCleared
            } catch {
                sleepGuardError = error.localizedDescription
                if telem.adapterBlocked {
                    let fallbackMode: ControlMode = (controlMode == .managed) ? .managed : .normal
                    let fallbackPhase: CyclePhase = (fallbackMode == .managed) ? .recharging : .idle
                    enterPendingRestoreLocked(
                        targetMode: fallbackMode,
                        targetPhase: fallbackPhase,
                        reason: "sleep_guard_failed",
                        atPercent: telem.batteryPercent,
                        preserveReason: false,
                        releaseSleepGuard: true
                    )
                }
                bumpRevLocked()
                throw error
            }
        } else if !config.clamshellKeepAwake && !pendingRestore {
            _ = sleepGuard.release()
            sleepGuardError = nil
        }

        if !telem.adapterBlocked {
            do {
                try hardware.setAdapterBlocked(true)
            } catch {
                let verify = hardware.readTelemetry()
                let isReadbackMismatch: Bool
                if case HardwarePowerError.smcReadbackMismatch = error {
                    isReadbackMismatch = true
                } else {
                    isReadbackMismatch = false
                }

                if isReadbackMismatch || !verify.adapterControlAvailable || verify.adapterBlocked {
                    let fallbackMode: ControlMode = (controlMode == .managed) ? .managed : .normal
                    let fallbackPhase: CyclePhase = (fallbackMode == .managed) ? .recharging : .idle
                    enterPendingRestoreLocked(
                        targetMode: fallbackMode,
                        targetPhase: fallbackPhase,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: true,
                        releaseSleepGuard: !config.clamshellKeepAwake
                    )
                    bumpRevLocked()
                } else if !config.clamshellKeepAwake {
                    _ = sleepGuard.release()
                }
                throw error
            }
        }

        controlMode = .managed
        cyclePhase = .discharging
        normalCeilingActive = false
        controlOff = false
        pendingRestore = false
        clearAutoRestoreRecordLocked()
        cycleTransition = transition
        persistRuntimeStateLocked()
        bumpRevLocked()
    }

    private func disableToNormalLocked() throws {
        upgradeHandoffArmed = false
        handoffBootUUID = nil
        handoffUptimeDeadline = nil
        handoffStore.clear()

        controlMode = .normal
        cyclePhase = .idle
        normalCeilingEnabled = false
        normalCeilingActive = false
        controlOff = true
        lastNormalChieToggleUptime = nil
        clearAutoRestoreRecordLocked()
        pendingRestore = true
        pendingRestoreReleaseSleepGuard = !config.clamshellKeepAwake
        persistRuntimeStateLocked()

        let (ok, err) = attemptFullHardwareRestoreLocked(releaseSleepGuard: pendingRestoreReleaseSleepGuard)
        if ok {
            pendingRestore = false
            pendingRestoreReleaseSleepGuard = false
            persistRuntimeStateLocked()
            _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
            bumpRevLocked()
            return
        }

        bumpRevLocked()
        throw err ?? HardwarePowerError.smcReadbackMismatch(expectedBlocked: false)
    }

    // Atomic single-lock transition into .normal mode, computing target hardware state without redundant blips.
    private func transitionToNormalLocked(targetNormalEnabled: Bool) throws {
        upgradeHandoffArmed = false
        handoffBootUUID = nil
        handoffUptimeDeadline = nil
        handoffStore.clear()
        controlOff = false

        let effectiveEnabled = targetNormalEnabled && (config.normalMaxBatteryPercent < 100)
        let telem = hardware.readTelemetry()
        let thermalSafe = evaluateAndCheckThermalSafeForEntryLocked(telem: telem)

        let canEngageCeiling = effectiveEnabled
            && thermalSafe
            && !pendingRestore
            && !shuttingDown
            && !frozenForLifecycle
            && telem.physicallyPluggedIn
            && telem.batteryPercent > Self.normalHardSafetyFloorPercent
            && telem.batteryPercent >= config.normalMaxBatteryPercent

        if canEngageCeiling && telem.chargeInhibitAvailable {
            if telem.adapterBlocked || !telem.adapterControlAvailable {
                do {
                    try hardware.setAdapterBlocked(false)
                } catch {
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                    bumpRevLocked()
                    throw error
                }
                let verify = hardware.readTelemetry()
                guard verify.adapterControlAvailable && !verify.adapterBlocked else {
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                    bumpRevLocked()
                    throw HardwarePowerError.smcReadbackMismatch(expectedBlocked: false)
                }
            }
            if !config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot) {
                if !sleepGuard.release() {
                    sleepGuardError = "System sleep restoration read-back pending; retrying"
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                    bumpRevLocked()
                    throw ControllerError.restoreVerificationFailed("SleepDisabled read-back did not confirm restoration; snapshot preserved")
                }
                sleepGuardError = nil
            }
            if !telem.chargeInhibited {
                do {
                    try hardware.setChargeInhibited(true)
                } catch {
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                    bumpRevLocked()
                    throw error
                }
            }
            controlMode = .normal
            cyclePhase = .idle
            normalCeilingEnabled = effectiveEnabled
            normalCeilingActive = true
            controlOff = false
            pendingRestore = false
            clearAutoRestoreRecordLocked()
            persistRuntimeStateLocked()
            _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
            bumpRevLocked()
            return
        }

        if canEngageCeiling
            && !telem.chargeInhibitAvailable
            && telem.smcAvailable
            && telem.adapterControlAvailable
            && !(config.clamshellKeepAwake && sleepGuardPausedByExternalClear) {
            if telem.chargeInhibited {
                do {
                    try hardware.setChargeInhibited(false)
                } catch {
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                    bumpRevLocked()
                    throw error
                }
            }
            if config.clamshellKeepAwake {
                do {
                    try sleepGuard.acquire()
                    sleepGuardError = nil
                } catch SleepGuardError.externallyCleared {
                    recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(
                        targetMode: .normal,
                        targetPhase: .idle,
                        reason: "external_sleep_restored",
                        atPercent: telem.batteryPercent,
                        preserveReason: false,
                        releaseSleepGuard: true
                    )
                    bumpRevLocked()
                    throw SleepGuardError.externallyCleared
                } catch {
                    sleepGuardError = error.localizedDescription
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(
                        targetMode: .normal,
                        targetPhase: .idle,
                        reason: "sleep_guard_failed",
                        atPercent: telem.batteryPercent,
                        preserveReason: false,
                        releaseSleepGuard: true
                    )
                    bumpRevLocked()
                    throw error
                }
            } else if !config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot) {
                if sleepGuard.release() {
                    sleepGuardError = nil
                } else {
                    sleepGuardError = "System sleep restoration read-back pending; retrying"
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                    bumpRevLocked()
                    throw ControllerError.restoreVerificationFailed("SleepDisabled read-back did not confirm restoration; snapshot preserved")
                }
            }

            if !telem.adapterBlocked {
                do {
                    try hardware.setAdapterBlocked(true)
                } catch {
                    normalCeilingEnabled = effectiveEnabled
                    normalCeilingActive = false
                    enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                    bumpRevLocked()
                    throw error
                }
            }

            let verify = hardware.readTelemetry()
            guard verify.adapterControlAvailable && verify.adapterBlocked else {
                normalCeilingEnabled = effectiveEnabled
                normalCeilingActive = false
                enterPendingRestoreLocked(targetMode: .normal, targetPhase: .idle, reason: nil, atPercent: nil, preserveReason: false)
                bumpRevLocked()
                throw HardwarePowerError.smcReadbackMismatch(expectedBlocked: true)
            }

            controlMode = .normal
            cyclePhase = .idle
            normalCeilingEnabled = effectiveEnabled
            normalCeilingActive = true
            controlOff = false
            lastNormalChieToggleUptime = uptimeProvider()
            pendingRestore = false
            clearAutoRestoreRecordLocked()
            persistRuntimeStateLocked()
            bumpRevLocked()
            return
        }

        controlMode = .normal
        cyclePhase = .idle
        normalCeilingEnabled = effectiveEnabled
        normalCeilingActive = false
        controlOff = false
        lastNormalChieToggleUptime = nil
        clearAutoRestoreRecordLocked()

        let needsRestore = pendingRestore
            || telem.adapterBlocked
            || !telem.adapterControlAvailable
            || telem.chargeInhibited
            || (!config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot))

        if needsRestore {
            pendingRestore = true
            pendingRestoreReleaseSleepGuard = pendingRestoreReleaseSleepGuard || !config.clamshellKeepAwake
            persistRuntimeStateLocked()
            let (ok, err) = attemptFullHardwareRestoreLocked(releaseSleepGuard: pendingRestoreReleaseSleepGuard)
            if ok {
                pendingRestore = false
                pendingRestoreReleaseSleepGuard = false
                persistRuntimeStateLocked()
                _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                bumpRevLocked()
                return
            }
            bumpRevLocked()
            throw err ?? HardwarePowerError.smcReadbackMismatch(expectedBlocked: false)
        }

        pendingRestore = false
        pendingRestoreReleaseSleepGuard = false
        persistRuntimeStateLocked()
        _ = reconcileAlwaysOnSleepGuardLocked(telem: telem)
        bumpRevLocked()
    }

    private func setModeLocked(
        _ mode: ControlMode,
        overrideMinPercent: Int?,
        overrideMaxPercent: Int?,
        overrideNormalMaxPercent: Int?,
        overrideNormalCeilingEnabled: Bool?,
        overrideClamshell: Bool?,
        expectedInstanceId: String?,
        expectedStateRev: UInt64?
    ) throws -> PowerStatus {
        checkHandoffExpiryLocked()

        if (shuttingDown || frozenForLifecycle) && mode == .managed {
            throw ControllerError.lifecycleFrozen
        }
        try validateOptimisticConcurrencyLocked(
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )

        let hasConfigOverride = (overrideMinPercent != nil
            || overrideMaxPercent != nil
            || overrideNormalMaxPercent != nil
            || overrideClamshell != nil)
        var candidateConfig = config
        if let minP = overrideMinPercent { candidateConfig.minBatteryPercent = minP }
        if let maxP = overrideMaxPercent { candidateConfig.maxBatteryPercent = maxP }
        if let normalMaxP = overrideNormalMaxPercent { candidateConfig.normalMaxBatteryPercent = normalMaxP }
        if let clamshell = overrideClamshell { candidateConfig.clamshellKeepAwake = clamshell }
        if hasConfigOverride {
            guard AppConfig.isValidRange(min: candidateConfig.minBatteryPercent, max: candidateConfig.maxBatteryPercent) else {
                throw ControllerError.invalidBatteryRange(
                    min: candidateConfig.minBatteryPercent,
                    max: candidateConfig.maxBatteryPercent
                )
            }
            guard AppConfig.isValidNormalMaxPercent(candidateConfig.normalMaxBatteryPercent) else {
                throw ControllerError.invalidNormalMaxPercent(candidateConfig.normalMaxBatteryPercent)
            }
        }

        if mode == .managed {
            if pendingRestore {
                throw ControllerError.pendingRestoreInProgress
            }

            if controlMode == .managed {
                if hasConfigOverride && candidateConfig != config {
                    let oldMax = config.maxBatteryPercent
                    try configStore.save(candidateConfig)
                    config = candidateConfig
                    if let clamshell = overrideClamshell {
                        clearExternalSleepPauseLocked(explicitEnable: clamshell)
                    }
                    bumpRevLocked()
                    if cyclePhase == .holding && config.maxBatteryPercent > oldMax {
                        let telem = hardware.readTelemetry()
                        if telem.batteryPercent >= 0 && telem.batteryPercent < config.maxBatteryPercent {
                            if telem.chargeInhibited {
                                try? hardware.setChargeInhibited(false)
                            }
                            cyclePhase = .recharging
                            persistRuntimeStateLocked()
                            bumpRevLocked()
                        }
                    }
                    _ = reconcileLocked()
                } else if let clamshell = overrideClamshell {
                    clearExternalSleepPauseLocked(explicitEnable: clamshell)
                    _ = reconcileLocked()
                }
                return buildStatusLocked(daemonRunning: true)
            }

            let telem = hardware.readTelemetry()
            guard telem.adapterControlAvailable else {
                throw HardwarePowerError.adapterControlUnsupported
            }
            guard telem.batteryPercent >= 0 else {
                throw ControllerError.batteryUnknown
            }

            let thermalSafe = evaluateAndCheckThermalSafeForEntryLocked(telem: telem)
            if telem.batteryPercent > candidateConfig.minBatteryPercent && !thermalSafe {
                throw ControllerError.thermalLockout
            }

            if hasConfigOverride && candidateConfig != config {
                try configStore.save(candidateConfig)
                config = candidateConfig
                bumpRevLocked()
            }
            if let clamshell = overrideClamshell {
                clearExternalSleepPauseLocked(explicitEnable: clamshell)
            }

            if telem.batteryPercent > config.minBatteryPercent {
                try enterDischargingLocked(telem: telem)
            } else {
                normalCeilingActive = false
                controlOff = false
                cycleTransition = nil
                let needsRestore = telem.adapterBlocked
                    || telem.chargeInhibited
                    || (!config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot))
                if needsRestore {
                    enterPendingRestoreLocked(
                        targetMode: .managed,
                        targetPhase: .recharging,
                        reason: nil,
                        atPercent: nil,
                        preserveReason: false,
                        releaseSleepGuard: !config.clamshellKeepAwake
                    )
                    if !pendingRestore {
                        _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                    }
                    bumpRevLocked()
                } else {
                    controlMode = .managed
                    cyclePhase = .recharging
                    pendingRestore = false
                    clearAutoRestoreRecordLocked()
                    persistRuntimeStateLocked()
                    _ = reconcileAlwaysOnSleepGuardLocked(telem: telem)
                    bumpRevLocked()
                }
            }
        } else {
            if hasConfigOverride && candidateConfig != config {
                try configStore.save(candidateConfig)
                config = candidateConfig
            }
            if let clamshell = overrideClamshell {
                clearExternalSleepPauseLocked(explicitEnable: clamshell)
            }
            let targetEnabled = overrideNormalCeilingEnabled ?? (config.normalMaxBatteryPercent < 100)
            try transitionToNormalLocked(targetNormalEnabled: targetEnabled)
        }

        return buildStatusLocked(daemonRunning: true)
    }

    private func setEnabledLocked(
        _ enabled: Bool,
        overrideMinPercent: Int?,
        overrideMaxPercent: Int?,
        overrideClamshell: Bool?,
        expectedInstanceId: String?,
        expectedStateRev: UInt64?
    ) throws -> PowerStatus {
        checkHandoffExpiryLocked()

        if (shuttingDown || frozenForLifecycle) && enabled {
            throw ControllerError.lifecycleFrozen
        }
        try validateOptimisticConcurrencyLocked(
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        )

        let hasConfigOverride = (overrideMinPercent != nil || overrideMaxPercent != nil || overrideClamshell != nil)
        var candidateConfig = config
        if let minP = overrideMinPercent { candidateConfig.minBatteryPercent = minP }
        if let maxP = overrideMaxPercent { candidateConfig.maxBatteryPercent = maxP }
        if let clamshell = overrideClamshell { candidateConfig.clamshellKeepAwake = clamshell }
        if hasConfigOverride {
            guard candidateConfig.isValid else {
                throw ControllerError.invalidBatteryRange(
                    min: candidateConfig.minBatteryPercent,
                    max: candidateConfig.maxBatteryPercent
                )
            }
        }

        if enabled {
            if pendingRestore {
                throw ControllerError.pendingRestoreInProgress
            }
            let telem = hardware.readTelemetry()
            if !telem.adapterControlAvailable {
                throw HardwarePowerError.adapterControlUnsupported
            }
            if telem.batteryPercent < 0 {
                throw ControllerError.batteryUnknown
            }
            if telem.batteryPercent <= candidateConfig.minBatteryPercent {
                throw ControllerError.batteryBelowFloor(
                    current: telem.batteryPercent,
                    floor: candidateConfig.minBatteryPercent
                )
            }
            guard evaluateAndCheckThermalSafeForEntryLocked(telem: telem) else {
                throw ControllerError.thermalLockout
            }

            if hasConfigOverride && candidateConfig != config {
                try configStore.save(candidateConfig)
                config = candidateConfig
                bumpRevLocked()
            }
            if let clamshell = overrideClamshell {
                clearExternalSleepPauseLocked(explicitEnable: clamshell)
            }

            try enterDischargingLocked(telem: telem)
        } else {
            if hasConfigOverride && candidateConfig != config {
                try configStore.save(candidateConfig)
                config = candidateConfig
            }
            if let clamshell = overrideClamshell {
                clearExternalSleepPauseLocked(explicitEnable: clamshell)
            }
            try disableToNormalLocked()
        }

        return buildStatusLocked(daemonRunning: true)
    }

    // Opt in only at steady-state exits where no adapter or charge-control
    // write was attempted. All other exits retain the independent hardware sweep.
    private func reconcileLocked(onStableSample: ((PowerTelemetry) -> Void)? = nil) -> ReconcileOutcome {
        checkHandoffExpiryLocked()

        // 1. Highest priority: pendingRestore must verify CHIE=0x00, !chargeInhibited, and SleepGuard (when releasing).
        if pendingRestore {
            let curTelem = hardware.readTelemetry()
            let unreadableBattery = curTelem.batteryPercent < 0
            let thermalHazard = isOverTempOrThermalHazard(telem: curTelem, thermal: thermalStateProvider()) || !curTelem.batteryTempValid
            var runtimeDirty = false
            if thermalHazard {
                thermalLockoutActive = true
                consecutiveCoolSamples = 0
                if autoRestoredReason == nil {
                    autoRestoredReason = "thermal_safety"
                    autoRestoredAtPercent = curTelem.batteryPercent >= 0 ? curTelem.batteryPercent : nil
                    autoRestoredAtISO = isoFormatter.string(from: nowProvider())
                    runtimeDirty = true
                }
            }
            if unreadableBattery || thermalHazard || !config.clamshellKeepAwake || shuttingDown {
                if !pendingRestoreReleaseSleepGuard {
                    pendingRestoreReleaseSleepGuard = true
                    runtimeDirty = true
                }
            }
            if runtimeDirty {
                persistRuntimeStateLocked()
            }
            let releaseSleep = pendingRestoreReleaseSleepGuard || !config.clamshellKeepAwake || shuttingDown
            let (ok, err) = attemptFullHardwareRestoreLocked(releaseSleepGuard: releaseSleep)
            if ok {
                pendingRestore = false
                pendingRestoreReleaseSleepGuard = false
                persistRuntimeStateLocked()
                _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                bumpRevLocked()
                return .restoredPending
            }
            return .hardwareError(err?.localizedDescription ?? "Waiting for AC restoration read-back")
        }

        // 2. Normal mode: enforce optional normal charge ceiling or keep hardware clean.
        if controlMode == .normal {
            return reconcileNormalLocked(bypassCooldown: false, onStableSample: onStableSample)
        }

        // 3. Managed mode state machine
        let telem = hardware.readTelemetry()

        switch cyclePhase {
        case .discharging:
            if telem.batteryPercent < 0 {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: "battery_unreadable",
                    atPercent: nil,
                    preserveReason: false
                )
                bumpRevLocked()
                return .autoRestoredUnknownBattery
            }

            // Thermal safety emergency cutoff (battery >= 45°C, sensor fault/missing, critical, or clamshell + serious).
            if shouldTriggerActiveThermalCutoffLocked(telem: telem) {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: "thermal_safety",
                    atPercent: telem.batteryPercent,
                    preserveReason: false
                )
                bumpRevLocked()
                return .autoRestoredThermalSafety
            }

            if telem.batteryPercent <= config.minBatteryPercent {
                let needsRestore = telem.adapterBlocked
                    || !telem.adapterControlAvailable
                    || telem.chargeInhibited
                    || (!config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot))

                controlMode = .managed
                cyclePhase = .recharging
                cycleTransition = "hit_floor"
                autoRestoredReason = "low_battery_floor"
                autoRestoredAtPercent = telem.batteryPercent
                autoRestoredAtISO = isoFormatter.string(from: nowProvider())

                if needsRestore {
                    pendingRestore = true
                    pendingRestoreReleaseSleepGuard = !config.clamshellKeepAwake
                    persistRuntimeStateLocked()
                    let (ok, err) = attemptFullHardwareRestoreLocked(releaseSleepGuard: pendingRestoreReleaseSleepGuard)
                    if ok {
                        pendingRestore = false
                        pendingRestoreReleaseSleepGuard = false
                        persistRuntimeStateLocked()
                        _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                        bumpRevLocked()
                        return .autoRestoredLowBattery(percent: telem.batteryPercent)
                    } else {
                        bumpRevLocked()
                        return .hardwareError(err?.localizedDescription ?? "Low-battery auto-restore pending read-back")
                    }
                } else {
                    pendingRestore = false
                    pendingRestoreReleaseSleepGuard = false
                    persistRuntimeStateLocked()
                    _ = reconcileAlwaysOnSleepGuardLocked(telem: telem)
                    bumpRevLocked()
                    return .autoRestoredLowBattery(percent: telem.batteryPercent)
                }
            }

            if !telem.physicallyPluggedIn {
                if telem.adapterBlocked {
                    do {
                        try hardware.setAdapterBlocked(false)
                        let verify = hardware.readTelemetry()
                        guard verify.adapterControlAvailable && !verify.adapterBlocked else {
                            enterPendingRestoreLocked(
                                targetMode: .managed,
                                targetPhase: .discharging,
                                reason: nil,
                                atPercent: nil,
                                preserveReason: true,
                                releaseSleepGuard: !config.clamshellKeepAwake
                            )
                            bumpRevLocked()
                            return .hardwareError("Unplug AC restore verification pending")
                        }
                        bumpRevLocked()
                    } catch {
                        enterPendingRestoreLocked(
                            targetMode: .managed,
                            targetPhase: .discharging,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: true,
                            releaseSleepGuard: !config.clamshellKeepAwake
                        )
                        bumpRevLocked()
                        return .hardwareError(error.localizedDescription)
                    }
                }
                if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry()) {
                    return sgOutcome
                }
                return .standbyUnplugged
            }

            if telem.chargeInhibited {
                try? hardware.setChargeInhibited(false)
            }

            if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                return sgOutcome
            }

            if config.clamshellKeepAwake && sleepGuardPausedByExternalClear {
                recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                if telem.adapterBlocked {
                    enterPendingRestoreLocked(
                        targetMode: .managed,
                        targetPhase: .recharging,
                        reason: "external_sleep_restored",
                        atPercent: telem.batteryPercent,
                        preserveReason: false,
                        releaseSleepGuard: true
                    )
                } else {
                    cyclePhase = .recharging
                    cycleTransition = nil
                    pendingRestore = false
                    persistRuntimeStateLocked()
                }
                bumpRevLocked()
                return .autoRestoredExternalSleep
            }

            if !telem.adapterBlocked {
                do {
                    try hardware.setAdapterBlocked(true)
                    bumpRevLocked()
                    return .reappliedBlock
                } catch {
                    let verify = hardware.readTelemetry()
                    let isMismatch: Bool
                    if case HardwarePowerError.smcReadbackMismatch = error {
                        isMismatch = true
                    } else {
                        isMismatch = false
                    }
                    if isMismatch || !verify.adapterControlAvailable || verify.adapterBlocked {
                        enterPendingRestoreLocked(
                            targetMode: .managed,
                            targetPhase: .recharging,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: true,
                            releaseSleepGuard: !config.clamshellKeepAwake
                        )
                        bumpRevLocked()
                    } else if !config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot) {
                        _ = sleepGuard.release()
                    }
                    return .hardwareError(error.localizedDescription)
                }
            }

            if !telem.chargeInhibited { onStableSample?(telem) }
            return .holdingBlock

        case .recharging:
            let thermalSafe = evaluateAndCheckThermalSafeForEntryLocked(telem: telem)

            if telem.adapterBlocked || !telem.adapterControlAvailable {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
                bumpRevLocked()
                return pendingRestore ? .hardwareError("Waiting for AC restoration read-back") : .restoredPending
            }
            let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem)
            if telem.chargeInhibited {
                do {
                    try hardware.setChargeInhibited(false)
                } catch {
                    return .hardwareError(error.localizedDescription)
                }
            }

            if telem.batteryPercent < 0 {
                return sgOutcome ?? .chargingToCeiling
            }

            if telem.batteryPercent >= config.maxBatteryPercent {
                if config.maxBatteryPercent >= 100 {
                    clearAutoRestoreRecordLocked()
                    cyclePhase = .holding
                    cycleTransition = nil
                    persistRuntimeStateLocked()
                    bumpRevLocked()
                    return .holdingCeilingFull
                }

                // Respect thermal lockout before re-engaging charge inhibit or cycling back to discharge.
                guard thermalSafe && !thermalLockoutActive else {
                    return sgOutcome ?? .chargingToCeiling
                }

                if telem.chargeInhibitAvailable {
                    if !telem.chargeInhibited {
                        do {
                            try hardware.setChargeInhibited(true)
                        } catch {
                            return .hardwareError(error.localizedDescription)
                        }
                    }
                    clearAutoRestoreRecordLocked()
                    cyclePhase = .holding
                    cycleTransition = nil
                    persistRuntimeStateLocked()
                    bumpRevLocked()
                    return .holdingCeilingPassthrough
                }

                guard telem.smcAvailable else {
                    return .chargingToCeiling
                }
                if shuttingDown || frozenForLifecycle {
                    return .idle
                }

                if !telem.physicallyPluggedIn {
                    clearAutoRestoreRecordLocked()
                    cyclePhase = .discharging
                    cycleTransition = "hit_ceiling"
                    persistRuntimeStateLocked()
                    bumpRevLocked()
                    return .cycledToDischarge(percent: telem.batteryPercent)
                }

                if config.clamshellKeepAwake && sleepGuardPausedByExternalClear {
                    let needsPersist = (autoRestoredReason != "external_sleep_restored" || cycleTransition != nil)
                    recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                    cycleTransition = nil
                    if needsPersist {
                        persistRuntimeStateLocked()
                        bumpRevLocked()
                    }
                    return sgOutcome ?? .chargingToCeiling
                }

                if config.clamshellKeepAwake {
                    do {
                        try sleepGuard.acquire()
                        sleepGuardError = nil
                    } catch SleepGuardError.externallyCleared {
                        recordExternalSleepPauseLocked(atPercent: telem.batteryPercent)
                        cycleTransition = nil
                        persistRuntimeStateLocked()
                        bumpRevLocked()
                        return .autoRestoredExternalSleep
                    } catch {
                        let msg = error.localizedDescription
                        sleepGuardError = msg
                        bumpRevLocked()
                        return .autoRestoredSleepGuardFailed(msg)
                    }
                }
                do {
                    try hardware.setAdapterBlocked(true)
                    clearAutoRestoreRecordLocked()
                    cyclePhase = .discharging
                    cycleTransition = "hit_ceiling"
                    pendingRestore = false
                    persistRuntimeStateLocked()
                    bumpRevLocked()
                    return .cycledToDischarge(percent: telem.batteryPercent)
                } catch {
                    let verify = hardware.readTelemetry()
                    if !verify.adapterControlAvailable || verify.adapterBlocked {
                        enterPendingRestoreLocked(
                            targetMode: .managed,
                            targetPhase: .recharging,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: true,
                            releaseSleepGuard: !config.clamshellKeepAwake
                        )
                    } else if !config.clamshellKeepAwake {
                        _ = sleepGuard.release()
                    }
                    bumpRevLocked()
                    return .hardwareError(error.localizedDescription)
                }
            }

            if sgOutcome == nil && !telem.chargeInhibited { onStableSample?(telem) }
            return sgOutcome ?? .chargingToCeiling

        case .holding:
            if telem.adapterBlocked || !telem.adapterControlAvailable {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .holding,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
                bumpRevLocked()
                return pendingRestore ? .hardwareError("Waiting for AC restoration read-back") : .restoredPending
            }

            if telem.batteryPercent < 0 {
                if telem.chargeInhibited {
                    try? hardware.setChargeInhibited(false)
                }
                _ = reconcileAlwaysOnSleepGuardLocked(telem: telem)
                return .idle
            }

            if config.maxBatteryPercent >= 100 {
                _ = evaluateAndCheckThermalSafeForEntryLocked(telem: telem)
                let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem)
                if telem.chargeInhibited {
                    try? hardware.setChargeInhibited(false)
                }
                if telem.batteryPercent <= 97 {
                    cyclePhase = .recharging
                    persistRuntimeStateLocked()
                    bumpRevLocked()
                    return .resumedCeilingCharge
                }
                if sgOutcome == nil && !telem.chargeInhibited { onStableSample?(telem) }
                return sgOutcome ?? .holdingCeilingFull
            }

            // Thermal safety check while actively holding ceiling inhibit.
            if shouldTriggerActiveThermalCutoffLocked(telem: telem) {
                enterPendingRestoreLocked(
                    targetMode: .managed,
                    targetPhase: .recharging,
                    reason: "thermal_safety",
                    atPercent: telem.batteryPercent,
                    preserveReason: false,
                    releaseSleepGuard: true
                )
                bumpRevLocked()
                return .autoRestoredThermalSafety
            }
            let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem)

            if telem.batteryPercent <= (config.maxBatteryPercent - 3) || telem.batteryPercent <= config.minBatteryPercent {
                if telem.chargeInhibited {
                    do {
                        try hardware.setChargeInhibited(false)
                    } catch {
                        return .hardwareError(error.localizedDescription)
                    }
                }
                cyclePhase = .recharging
                cycleTransition = nil
                persistRuntimeStateLocked()
                bumpRevLocked()
                return .resumedCeilingCharge
            }

            if telem.chargeInhibitAvailable {
                if !telem.chargeInhibited {
                    do {
                        try hardware.setChargeInhibited(true)
                        bumpRevLocked()
                    } catch {
                        return .hardwareError(error.localizedDescription)
                    }
                }
                if sgOutcome == nil && telem.chargeInhibited { onStableSample?(telem) }
                return sgOutcome ?? .holdingCeilingPassthrough
            }

            if telem.smcAvailable {
                cyclePhase = .recharging
                cycleTransition = nil
                persistRuntimeStateLocked()
                bumpRevLocked()
            }
            return sgOutcome ?? .holdingCeilingPassthrough

        case .idle:
            controlMode = .normal
            cyclePhase = .idle
            persistRuntimeStateLocked()
            return .idle
        }
    }

    private func reconcileNormalLocked(
        bypassCooldown: Bool, onStableSample: ((PowerTelemetry) -> Void)? = nil
    ) -> ReconcileOutcome {
        let telem = hardware.readTelemetry()

        if !normalCeilingEnabled || config.normalMaxBatteryPercent >= 100 {
            _ = evaluateAndCheckThermalSafeForEntryLocked(telem: telem)
            normalCeilingActive = false
            let needsRestore = telem.adapterBlocked
                || telem.chargeInhibited
                || (!config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot))
            if needsRestore {
                enterPendingRestoreLocked(
                    targetMode: .normal,
                    targetPhase: .idle,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
                if !pendingRestore {
                    _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                }
                bumpRevLocked()
                return pendingRestore ? .hardwareError("Waiting for AC restoration read-back") : .restoredPending
            }
            if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                return sgOutcome
            }
            onStableSample?(telem)
            return .idle
        }

        // Thermal cutoff & hysteresis lockout in normal-mode cap-hold (both passthrough inhibit and CHIE sailing!).
        let wasBlockingOrInhibiting = normalCeilingActive || telem.adapterBlocked || telem.chargeInhibited
        if wasBlockingOrInhibiting && shouldTriggerActiveThermalCutoffLocked(telem: telem) {
            normalCeilingActive = false
            lastNormalChieToggleUptime = nil
            enterPendingRestoreLocked(
                targetMode: .normal,
                targetPhase: .idle,
                reason: "thermal_safety",
                atPercent: telem.batteryPercent >= 0 ? telem.batteryPercent : nil,
                preserveReason: false,
                releaseSleepGuard: true
            )
            bumpRevLocked()
            return .autoRestoredThermalSafety
        }

        let thermalSafeForEntry = evaluateAndCheckThermalSafeForEntryLocked(telem: telem)

        if !telem.physicallyPluggedIn || telem.batteryPercent < 0 || telem.batteryPercent <= Self.normalHardSafetyFloorPercent {
            let wasActive = normalCeilingActive
            let releaseSleep = (telem.batteryPercent < 0) || !config.clamshellKeepAwake
            let needsRestore = wasActive
                || telem.adapterBlocked
                || telem.chargeInhibited
                || (releaseSleep && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot))
            if needsRestore {
                normalCeilingActive = false
                let reason: String? = (telem.batteryPercent < 0 && (wasActive || telem.adapterBlocked)) ? "battery_unreadable" : nil
                enterPendingRestoreLocked(
                    targetMode: .normal,
                    targetPhase: .idle,
                    reason: reason,
                    atPercent: nil,
                    preserveReason: reason == nil,
                    releaseSleepGuard: releaseSleep
                )
                if !pendingRestore {
                    lastNormalChieToggleUptime = nil
                    if !releaseSleep {
                        _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                    }
                }
                bumpRevLocked()
                return pendingRestore
                    ? .hardwareError("Normal ceiling safety restore pending read-back")
                    : .normalCeilingSafetyRestored
            }
            if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                return sgOutcome
            }
            return .idle
        }

        let ceiling = config.normalMaxBatteryPercent
        let resumeThreshold = ceiling - 3

        if telem.chargeInhibitAvailable {
            if telem.adapterBlocked || !telem.adapterControlAvailable {
                enterPendingRestoreLocked(
                    targetMode: .normal,
                    targetPhase: .idle,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
                bumpRevLocked()
                return pendingRestore ? .hardwareError("Waiting for AC restoration read-back") : .restoredPending
            }
            let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem)

            let shouldHold = ((telem.batteryPercent >= ceiling)
                || (normalCeilingActive && telem.batteryPercent > resumeThreshold))
                && thermalSafeForEntry
                && !thermalLockoutActive

            if shouldHold {
                if shuttingDown || frozenForLifecycle {
                    return .idle
                }
                if !telem.chargeInhibited {
                    do {
                        try hardware.setChargeInhibited(true)
                        normalCeilingActive = true
                        bumpRevLocked()
                    } catch {
                        return .hardwareError(error.localizedDescription)
                    }
                } else if !normalCeilingActive {
                    normalCeilingActive = true
                    bumpRevLocked()
                }
                return .normalCeilingHoldingPassthrough
            } else {
                let wasActive = normalCeilingActive || telem.chargeInhibited
                if telem.chargeInhibited {
                    do {
                        try hardware.setChargeInhibited(false)
                        normalCeilingActive = false
                        bumpRevLocked()
                        return .normalCeilingResumedCharge
                    } catch {
                        normalCeilingActive = false
                        enterPendingRestoreLocked(
                            targetMode: .normal,
                            targetPhase: .idle,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: true,
                            releaseSleepGuard: !config.clamshellKeepAwake
                        )
                        bumpRevLocked()
                        return .hardwareError(error.localizedDescription)
                    }
                }
                if normalCeilingActive {
                    normalCeilingActive = false
                    bumpRevLocked()
                    return .normalCeilingResumedCharge
                }
                return wasActive ? .normalCeilingResumedCharge : (sgOutcome ?? .idle)
            }
        }

        if !telem.smcAvailable || !telem.adapterControlAvailable {
            if normalCeilingActive || telem.adapterBlocked || (!config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot)) {
                normalCeilingActive = false
                enterPendingRestoreLocked(
                    targetMode: .normal,
                    targetPhase: .idle,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
                bumpRevLocked()
                return .hardwareError("Unable to verify SMC adapter control capability; restoring AC")
            }
            if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                return sgOutcome
            }
            return .idle
        }

        if telem.chargeInhibited {
            try? hardware.setChargeInhibited(false)
        }

        let shouldSailingBlock = ((telem.batteryPercent >= ceiling)
            || (normalCeilingActive && telem.batteryPercent > resumeThreshold))
            && thermalSafeForEntry
            && !(config.clamshellKeepAwake && sleepGuardPausedByExternalClear)

        if shouldSailingBlock {
            if shuttingDown || frozenForLifecycle {
                return .idle
            }

            if !normalCeilingActive && !bypassCooldown,
               let last = lastNormalChieToggleUptime,
               (uptimeProvider() - last) < Self.normalChieCooldownSeconds {
                if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                    return sgOutcome
                }
                return .idle
            }

            if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                return sgOutcome
            }

            if !telem.adapterBlocked {
                do {
                    try hardware.setAdapterBlocked(true)
                    let wasActive = normalCeilingActive
                    normalCeilingActive = true
                    if !wasActive {
                        lastNormalChieToggleUptime = uptimeProvider()
                    }
                    bumpRevLocked()
                    return wasActive ? .reappliedBlock : .normalCeilingSailingBlock
                } catch {
                    let verify = hardware.readTelemetry()
                    let isMismatch: Bool
                    if case HardwarePowerError.smcReadbackMismatch = error {
                        isMismatch = true
                    } else {
                        isMismatch = false
                    }
                    normalCeilingActive = false
                    if isMismatch || !verify.adapterControlAvailable || verify.adapterBlocked {
                        enterPendingRestoreLocked(
                            targetMode: .normal,
                            targetPhase: .idle,
                            reason: nil,
                            atPercent: nil,
                            preserveReason: true,
                            releaseSleepGuard: !config.clamshellKeepAwake
                        )
                        bumpRevLocked()
                    } else if !config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot) {
                        _ = sleepGuard.release()
                    }
                    return .hardwareError(error.localizedDescription)
                }
            }

            if !normalCeilingActive {
                normalCeilingActive = true
                lastNormalChieToggleUptime = uptimeProvider()
                bumpRevLocked()
            }
            return .normalCeilingSailingBlock
        } else {
            if normalCeilingActive {
                if !bypassCooldown && thermalSafeForEntry && !(config.clamshellKeepAwake && sleepGuardPausedByExternalClear),
                   let last = lastNormalChieToggleUptime,
                   (uptimeProvider() - last) < Self.normalChieCooldownSeconds {
                    if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                        return sgOutcome
                    }
                    return .normalCeilingSailingBlock
                }

                normalCeilingActive = false
                enterPendingRestoreLocked(
                    targetMode: .normal,
                    targetPhase: .idle,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
                if !pendingRestore {
                    lastNormalChieToggleUptime = uptimeProvider()
                    _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                    bumpRevLocked()
                    return .normalCeilingResumedCharge
                }
                bumpRevLocked()
                return .hardwareError("Normal ceiling AC restore pending read-back")
            }

            if telem.adapterBlocked || (!config.clamshellKeepAwake && (sleepGuard.isHeld || sleepGuard.hasPendingSnapshot)) {
                enterPendingRestoreLocked(
                    targetMode: .normal,
                    targetPhase: .idle,
                    reason: nil,
                    atPercent: nil,
                    preserveReason: true,
                    releaseSleepGuard: !config.clamshellKeepAwake
                )
                if !pendingRestore {
                    _ = reconcileAlwaysOnSleepGuardLocked(telem: hardware.readTelemetry())
                }
                bumpRevLocked()
                return pendingRestore ? .hardwareError("Waiting for AC restoration read-back") : .restoredPending
            }
            if let sgOutcome = reconcileAlwaysOnSleepGuardLocked(telem: telem) {
                return sgOutcome
            }
            return .idle
        }
    }

    private func buildStatusLocked(daemonRunning: Bool) -> PowerStatus {
        let telem = hardware.readTelemetry()
        return buildStatusWithTelemetryLocked(daemonRunning: daemonRunning, telem: telem)
    }

    private func buildStatusWithTelemetryLocked(daemonRunning: Bool, telem: PowerTelemetry) -> PowerStatus {
        let effectiveAutoRestoredReason = autoRestoredReason
            ?? ((config.clamshellKeepAwake && sleepGuardPausedByExternalClear) ? "external_sleep_restored" : nil)
        let effectiveAutoRestoredAtPercent = (effectiveAutoRestoredReason == "external_sleep_restored" && autoRestoredReason == nil)
            ? externalSleepPausedAtPercent
            : autoRestoredAtPercent
        let effectiveAutoRestoredAtISO = (effectiveAutoRestoredReason == "external_sleep_restored" && autoRestoredReason == nil)
            ? externalSleepPausedAtISO
            : autoRestoredAtISO
        return PowerStatus(
            apiVersion: AppConstants.apiVersion,
            daemonRunning: daemonRunning,
            daemonBuildId: daemonBuildId,
            daemonSourceHash: daemonSourceHash,
            instanceId: instanceId,
            stateRev: stateRev,
            controlMode: controlMode,
            cyclePhase: cyclePhase,
            pendingRestore: pendingRestore,
            normalCeilingEnabled: normalCeilingEnabled,
            normalCeilingActive: (controlMode == .normal && normalCeilingActive),
            controlOff: (controlMode == .normal && controlOff),
            cycleTransition: (controlMode == .managed ? cycleTransition : nil),
            telemetry: telem,
            config: config,
            sleepDisabledActive: sleepGuard.currentSleepDisabled,
            sleepGuardHeldByUs: sleepGuard.ownsSleepDisabled,
            sleepGuardError: sleepGuardError,
            autoUpgradeEnabled: false,
            batteryTempC: telem.batteryTempValid ? telem.batteryTempC : nil,
            autoRestoredReason: effectiveAutoRestoredReason,
            autoRestoredAtPercent: effectiveAutoRestoredAtPercent,
            autoRestoredAtISO: effectiveAutoRestoredAtISO,
            timestampISO: isoFormatter.string(from: nowProvider())
        )
    }
}
