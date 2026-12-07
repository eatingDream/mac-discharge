import Foundation

public enum BuildVersion {
    public static let version = "2.4.1" // x-release-please-version
    public static let apiVersion = 2
}

public enum AppConstants {
    public static let apiVersion = BuildVersion.apiVersion
    public static let socketPath = "/var/run/mac-discharge.sock"

    // Root-owned daemon paths (never writable by unprivileged users)
    public static let supportDir = "/Library/Application Support/MacDischarge"
    public static let configPath = "\(supportDir)/config.json"
    public static let sleepSnapshotPath = "\(supportDir)/sleep_snapshot.json"
    public static let handoffStatePath = "\(supportDir)/upgrade_handoff.json"
    public static let runtimeStatePath = "\(supportDir)/runtime_state.json"
    public static let allowedClientsPath = "\(supportDir)/allowed_clients.json"
    public static let installedDaemonPath = "/usr/local/libexec/mac-discharge-daemon"
    public static let launchDaemonLabel = "com.macdischarge.daemon"
    public static let launchDaemonPlist = "/Library/LaunchDaemons/\(launchDaemonLabel).plist"

    // User-owned foreground paths
    public static let launchAgentMenuBarLabel = "com.macdischarge.menubar"

    // Safe battery bounds (minimum floor raised to 10%, default 20%)
    public static let minAllowedBatteryPercent = 10
    public static let defaultMinBatteryPercent = 20
    public static let defaultMaxBatteryPercent = 95
    public static let defaultNormalMaxBatteryPercent = 95

    public static func userApplicationsAppPath(home: String = NSHomeDirectory()) -> String {
        return (home as NSString).appendingPathComponent("Applications/MacDischarge.app")
    }

    public static func userCLIPath(home: String = NSHomeDirectory()) -> String {
        return (home as NSString).appendingPathComponent(".local/bin/mac-discharge")
    }

    public static func userStateDir(home: String = NSHomeDirectory()) -> String {
        return (home as NSString).appendingPathComponent(".local/state/mac-discharge")
    }
}

public struct AppConfig: Codable, Equatable {
    public var minBatteryPercent: Int
    public var maxBatteryPercent: Int
    public var normalMaxBatteryPercent: Int
    public var clamshellKeepAwake: Bool

    public init(
        minBatteryPercent: Int = AppConstants.defaultMinBatteryPercent,
        maxBatteryPercent: Int = AppConstants.defaultMaxBatteryPercent,
        normalMaxBatteryPercent: Int = AppConstants.defaultNormalMaxBatteryPercent,
        clamshellKeepAwake: Bool = false
    ) {
        self.minBatteryPercent = minBatteryPercent
        self.maxBatteryPercent = maxBatteryPercent
        self.normalMaxBatteryPercent = normalMaxBatteryPercent
        self.clamshellKeepAwake = clamshellKeepAwake
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawMin = try c.decodeIfPresent(Int.self, forKey: .minBatteryPercent) ?? AppConstants.defaultMinBatteryPercent
        // Clamp legacy < 10% persisted configs safely to 10%.
        let normMin = max(AppConstants.minAllowedBatteryPercent, rawMin)
        let defaultMax = max(AppConstants.defaultMaxBatteryPercent, min(100, normMin + 20))
        let rawMax = try c.decodeIfPresent(Int.self, forKey: .maxBatteryPercent) ?? defaultMax
        let normMax = (rawMin < AppConstants.minAllowedBatteryPercent && rawMax < normMin + 20)
            ? min(100, normMin + 20)
            : rawMax
        self.minBatteryPercent = normMin
        self.maxBatteryPercent = normMax
        self.normalMaxBatteryPercent = try c.decodeIfPresent(Int.self, forKey: .normalMaxBatteryPercent) ?? AppConstants.defaultNormalMaxBatteryPercent
        self.clamshellKeepAwake = try c.decodeIfPresent(Bool.self, forKey: .clamshellKeepAwake) ?? false
    }

    public static func isValidRange(min: Int, max: Int) -> Bool {
        return (AppConstants.minAllowedBatteryPercent...80).contains(min)
            && (30...100).contains(max)
            && (max - min) >= 20
    }

    public static func isValidNormalMaxPercent(_ value: Int) -> Bool {
        return (50...100).contains(value)
    }

    public var isValid: Bool {
        return Self.isValidRange(min: minBatteryPercent, max: maxBatteryPercent)
            && Self.isValidNormalMaxPercent(normalMaxBatteryPercent)
    }
}

public struct PowerTelemetry: Codable, Equatable {
    public var smcAvailable: Bool
    public var adapterControlAvailable: Bool
    public var adapterKey: String
    public var adapterRawByte: UInt8
    public var adapterBlocked: Bool
    public var chargeInhibitAvailable: Bool
    public var chargeInhibited: Bool
    public var chargeInhibitKey: String
    public var batteryPercent: Int
    public var externalConnected: Bool
    public var rawExternalConnected: Bool
    public var acPresentFlag: Bool
    public var physicallyPluggedIn: Bool
    public var acPort: Int
    public var isCharging: Bool
    public var batteryWatts: Double
    public var adapterWatts: Double
    public var systemLoadWatts: Double
    public var adapterRatedWatts: Int
    public var adapterVoltageMV: Int
    public var adapterCurrentMA: Int
    public var adapterProtocol: String
    public var timeRemainingMinutes: Int
    public var batteryVoltageMV: Int
    public var batteryAmperageMA: Int
    public var batteryTempC: Double?
    public var batteryTempValid: Bool
    public var batteryTempFault: Bool
    public var clamshellClosed: Bool
    public var designCapacityMAh: Int?
    public var nominalCapacityMAh: Int?
    public var rawMaxCapacityMAh: Int?
    public var cycleCount: Int?

    public init(
        smcAvailable: Bool = true,
        adapterControlAvailable: Bool = true,
        adapterKey: String = "CHIE",
        adapterRawByte: UInt8 = 0,
        adapterBlocked: Bool = false,
        chargeInhibitAvailable: Bool = false,
        chargeInhibited: Bool = false,
        chargeInhibitKey: String = "",
        batteryPercent: Int = 50,
        externalConnected: Bool = false,
        rawExternalConnected: Bool = false,
        acPresentFlag: Bool = false,
        physicallyPluggedIn: Bool? = nil,
        acPort: Int = -1,
        isCharging: Bool = false,
        batteryWatts: Double = 0,
        adapterWatts: Double = 0,
        systemLoadWatts: Double = 0,
        adapterRatedWatts: Int = 0,
        adapterVoltageMV: Int = 0,
        adapterCurrentMA: Int = 0,
        adapterProtocol: String = "",
        timeRemainingMinutes: Int = -1,
        batteryVoltageMV: Int = 0,
        batteryAmperageMA: Int = 0,
        batteryTempC: Double? = 28.0,
        batteryTempValid: Bool = true,
        batteryTempFault: Bool = false,
        clamshellClosed: Bool = false,
        designCapacityMAh: Int? = nil,
        nominalCapacityMAh: Int? = nil,
        rawMaxCapacityMAh: Int? = nil,
        cycleCount: Int? = nil
    ) {
        self.smcAvailable = smcAvailable
        self.adapterControlAvailable = adapterControlAvailable
        self.adapterKey = adapterKey
        self.adapterRawByte = adapterRawByte
        self.adapterBlocked = adapterBlocked
        self.chargeInhibitAvailable = chargeInhibitAvailable
        self.chargeInhibited = chargeInhibited
        self.chargeInhibitKey = chargeInhibitKey
        self.batteryPercent = batteryPercent
        self.externalConnected = externalConnected
        self.rawExternalConnected = rawExternalConnected
        self.acPresentFlag = acPresentFlag
        self.physicallyPluggedIn = physicallyPluggedIn ?? (
            externalConnected || rawExternalConnected || acPresentFlag || acPort > 0
        )
        self.acPort = acPort
        self.isCharging = isCharging
        self.batteryWatts = batteryWatts
        self.adapterWatts = adapterWatts
        self.systemLoadWatts = systemLoadWatts
        self.adapterRatedWatts = adapterRatedWatts
        self.adapterVoltageMV = adapterVoltageMV
        self.adapterCurrentMA = adapterCurrentMA
        self.adapterProtocol = adapterProtocol
        self.timeRemainingMinutes = timeRemainingMinutes
        self.batteryVoltageMV = batteryVoltageMV
        self.batteryAmperageMA = batteryAmperageMA
        self.batteryTempC = batteryTempC
        self.batteryTempValid = batteryTempValid
        self.batteryTempFault = batteryTempFault
        self.clamshellClosed = clamshellClosed
        self.designCapacityMAh = designCapacityMAh
        self.nominalCapacityMAh = nominalCapacityMAh
        self.rawMaxCapacityMAh = rawMaxCapacityMAh
        self.cycleCount = cycleCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.smcAvailable = try c.decodeIfPresent(Bool.self, forKey: .smcAvailable) ?? false
        self.adapterControlAvailable = try c.decodeIfPresent(Bool.self, forKey: .adapterControlAvailable) ?? false
        self.adapterKey = try c.decodeIfPresent(String.self, forKey: .adapterKey) ?? ""
        self.adapterRawByte = try c.decodeIfPresent(UInt8.self, forKey: .adapterRawByte) ?? 0
        self.adapterBlocked = try c.decodeIfPresent(Bool.self, forKey: .adapterBlocked) ?? false
        self.chargeInhibitAvailable = try c.decodeIfPresent(Bool.self, forKey: .chargeInhibitAvailable) ?? false
        self.chargeInhibited = try c.decodeIfPresent(Bool.self, forKey: .chargeInhibited) ?? false
        self.chargeInhibitKey = try c.decodeIfPresent(String.self, forKey: .chargeInhibitKey) ?? ""
        self.batteryPercent = try c.decodeIfPresent(Int.self, forKey: .batteryPercent) ?? -1
        self.externalConnected = try c.decodeIfPresent(Bool.self, forKey: .externalConnected) ?? false
        self.rawExternalConnected = try c.decodeIfPresent(Bool.self, forKey: .rawExternalConnected) ?? false
        self.acPresentFlag = try c.decodeIfPresent(Bool.self, forKey: .acPresentFlag) ?? false
        self.acPort = try c.decodeIfPresent(Int.self, forKey: .acPort) ?? -1
        self.physicallyPluggedIn = try c.decodeIfPresent(Bool.self, forKey: .physicallyPluggedIn) ?? (
            self.externalConnected || self.rawExternalConnected || self.acPresentFlag || self.acPort > 0
        )
        self.isCharging = try c.decodeIfPresent(Bool.self, forKey: .isCharging) ?? false
        self.batteryWatts = try c.decodeIfPresent(Double.self, forKey: .batteryWatts) ?? 0
        self.adapterWatts = try c.decodeIfPresent(Double.self, forKey: .adapterWatts) ?? 0
        self.systemLoadWatts = try c.decodeIfPresent(Double.self, forKey: .systemLoadWatts) ?? 0
        self.adapterRatedWatts = try c.decodeIfPresent(Int.self, forKey: .adapterRatedWatts) ?? 0
        self.adapterVoltageMV = try c.decodeIfPresent(Int.self, forKey: .adapterVoltageMV) ?? 0
        self.adapterCurrentMA = try c.decodeIfPresent(Int.self, forKey: .adapterCurrentMA) ?? 0
        self.adapterProtocol = try c.decodeIfPresent(String.self, forKey: .adapterProtocol) ?? ""
        self.timeRemainingMinutes = try c.decodeIfPresent(Int.self, forKey: .timeRemainingMinutes) ?? -1
        self.batteryVoltageMV = try c.decodeIfPresent(Int.self, forKey: .batteryVoltageMV) ?? 0
        self.batteryAmperageMA = try c.decodeIfPresent(Int.self, forKey: .batteryAmperageMA) ?? 0
        let decodedTemp = try c.decodeIfPresent(Double.self, forKey: .batteryTempC)
        self.batteryTempC = decodedTemp
        self.batteryTempValid = try c.decodeIfPresent(Bool.self, forKey: .batteryTempValid) ?? (decodedTemp != nil)
        self.batteryTempFault = try c.decodeIfPresent(Bool.self, forKey: .batteryTempFault) ?? false
        self.clamshellClosed = try c.decodeIfPresent(Bool.self, forKey: .clamshellClosed) ?? false
        self.designCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .designCapacityMAh)
        self.nominalCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .nominalCapacityMAh)
        self.rawMaxCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .rawMaxCapacityMAh)
        self.cycleCount = try c.decodeIfPresent(Int.self, forKey: .cycleCount)
    }
}

public struct DaemonHandshake: Codable, Equatable {
    public var apiVersion: Int
    public var daemonBuildId: String
    public var daemonSourceHash: String
    public var instanceId: String
    public var keepAlive: Bool?

    public init(
        apiVersion: Int,
        daemonBuildId: String,
        daemonSourceHash: String,
        instanceId: String,
        keepAlive: Bool? = nil
    ) {
        self.apiVersion = apiVersion
        self.daemonBuildId = daemonBuildId
        self.daemonSourceHash = daemonSourceHash
        self.instanceId = instanceId
        self.keepAlive = keepAlive
    }
}

public enum ControlMode: String, Codable, Equatable {
    case normal
    case managed
}

public enum CyclePhase: String, Codable, Equatable {
    case idle
    case discharging
    case recharging
    case holding
}

public enum DisplayControlMode: String, Codable, Equatable {
    case managed
    case normalCeiling
    case full
    case off
}

public enum PhysicalPowerFlow: String, Equatable {
    case chargingOrHoldingAC
    case dischargingOrBlocked
}

public enum ClamshellSleepDisplayState: String, Codable, Equatable {
    case activeManaged
    case activeExternalManagedOn
    case activeExternalUnmanaged
    case standbyManaged
    case offUnmanaged
}

public struct PowerStatus: Codable, Equatable {
    public var apiVersion: Int
    public var daemonRunning: Bool
    public var daemonBuildId: String
    public var daemonSourceHash: String
    public var instanceId: String
    public var stateRev: UInt64

    public var controlMode: ControlMode
    public var cyclePhase: CyclePhase
    public var blockRequested: Bool
    public var pendingRestore: Bool
    public var adapterBlocked: Bool
    public var adapterControlAvailable: Bool
    public var adapterKey: String
    public var adapterRawByte: UInt8

    public var chargeInhibitAvailable: Bool
    public var chargeInhibited: Bool
    public var chargeInhibitKey: String
    public var chargeTargetActive: Bool
    public var ceilingMode: String

    public var batteryPercent: Int
    public var batteryTempC: Double?
    public var externalConnected: Bool
    public var rawExternalConnected: Bool
    public var acPresentFlag: Bool
    public var physicallyPluggedIn: Bool
    public var acPort: Int
    public var isCharging: Bool
    public var batteryWatts: Double
    public var adapterWatts: Double
    public var systemLoadWatts: Double
    public var adapterRatedWatts: Int
    public var adapterVoltageMV: Int
    public var adapterCurrentMA: Int
    public var adapterProtocol: String
    public var timeRemainingMinutes: Int

    public var minBatteryPercent: Int
    public var maxBatteryPercent: Int
    public var normalMaxBatteryPercent: Int
    public var normalCeilingEnabled: Bool
    public var normalCeilingActive: Bool
    public var controlOff: Bool
    public var cycleTransition: String?
    public var clamshellKeepAwake: Bool
    public var sleepDisabledActive: Bool
    public var sleepGuardHeldByUs: Bool
    public var sleepGuardError: String?
    public var autoUpgradeEnabled: Bool

    public var autoRestoredReason: String?
    public var autoRestoredAtPercent: Int?
    public var autoRestoredAtISO: String?
    public var timestampISO: String

    public var designCapacityMAh: Int?
    public var nominalCapacityMAh: Int?
    public var rawMaxCapacityMAh: Int?
    public var cycleCount: Int?
    public var systemHealthPercent: Int?
    public var rawHealthPercent: Double?

    public static func computeCeilingMode(maxBatteryPercent: Int, chargeInhibitAvailable: Bool) -> String {
        if maxBatteryPercent >= 100 {
            return "full"
        }
        return chargeInhibitAvailable ? "passthrough" : "cycle"
    }

    public static func computeBatteryHealth(
        designCapacityMAh: Int?,
        nominalCapacityMAh: Int?,
        rawMaxCapacityMAh: Int?
    ) -> (systemHealthPercent: Int?, rawHealthPercent: Double?) {
        guard let design = designCapacityMAh, design > 0 else {
            return (nil, nil)
        }
        let sysPct: Int? = {
            guard let nominal = nominalCapacityMAh, nominal > 0 else { return nil }
            return Int((Double(nominal) / Double(design) * 100.0).rounded())
        }()
        let rawPct: Double? = {
            guard let raw = rawMaxCapacityMAh, raw > 0 else { return nil }
            return (Double(raw) / Double(design) * 1000.0).rounded() / 10.0
        }()
        return (sysPct, rawPct)
    }

    public init(
        apiVersion: Int = AppConstants.apiVersion,
        daemonRunning: Bool,
        daemonBuildId: String = "",
        daemonSourceHash: String = "",
        instanceId: String = "",
        stateRev: UInt64 = 0,
        controlMode: ControlMode? = nil,
        cyclePhase: CyclePhase? = nil,
        blockRequested: Bool = false,
        pendingRestore: Bool = false,
        chargeTargetActive: Bool = false,
        normalCeilingEnabled: Bool = false,
        normalCeilingActive: Bool = false,
        controlOff: Bool = false,
        cycleTransition: String? = nil,
        telemetry: PowerTelemetry,
        config: AppConfig,
        sleepDisabledActive: Bool,
        sleepGuardHeldByUs: Bool,
        sleepGuardError: String? = nil,
        autoUpgradeEnabled: Bool = false,
        batteryTempC: Double? = nil,
        autoRestoredReason: String? = nil,
        autoRestoredAtPercent: Int? = nil,
        autoRestoredAtISO: String? = nil,
        timestampISO: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.apiVersion = apiVersion
        self.daemonRunning = daemonRunning
        self.daemonBuildId = daemonBuildId
        self.daemonSourceHash = daemonSourceHash
        self.instanceId = instanceId
        self.stateRev = stateRev

        let resolvedMode: ControlMode
        let resolvedPhase: CyclePhase
        if let explicitMode = controlMode {
            resolvedMode = explicitMode
            if explicitMode == .normal {
                resolvedPhase = .idle
            } else {
                resolvedPhase = cyclePhase ?? (blockRequested ? .discharging : (telemetry.chargeInhibited ? .holding : .recharging))
            }
            self.blockRequested = (resolvedMode == .managed && resolvedPhase == .discharging)
            self.chargeTargetActive = (resolvedMode == .managed && (resolvedPhase == .recharging || resolvedPhase == .holding))
        } else {
            self.blockRequested = blockRequested
            self.chargeTargetActive = chargeTargetActive
            if blockRequested {
                resolvedMode = .managed
                resolvedPhase = .discharging
            } else if chargeTargetActive {
                resolvedMode = .managed
                resolvedPhase = telemetry.chargeInhibited ? .holding : .recharging
            } else if telemetry.chargeInhibited {
                resolvedMode = .managed
                resolvedPhase = .holding
            } else {
                resolvedMode = .normal
                resolvedPhase = .idle
            }
        }
        self.controlMode = resolvedMode
        self.cyclePhase = resolvedPhase
        self.pendingRestore = pendingRestore
        self.adapterBlocked = telemetry.adapterBlocked
        self.adapterControlAvailable = telemetry.adapterControlAvailable
        self.adapterKey = telemetry.adapterKey
        self.adapterRawByte = telemetry.adapterRawByte
        self.chargeInhibitAvailable = telemetry.chargeInhibitAvailable
        self.chargeInhibited = telemetry.chargeInhibited
        self.chargeInhibitKey = telemetry.chargeInhibitKey
        self.ceilingMode = Self.computeCeilingMode(
            maxBatteryPercent: config.maxBatteryPercent,
            chargeInhibitAvailable: telemetry.chargeInhibitAvailable
        )
        self.batteryPercent = telemetry.batteryPercent
        self.batteryTempC = batteryTempC ?? (telemetry.batteryTempValid ? telemetry.batteryTempC : nil)
        self.externalConnected = telemetry.externalConnected
        self.rawExternalConnected = telemetry.rawExternalConnected
        self.acPresentFlag = telemetry.acPresentFlag
        self.physicallyPluggedIn = telemetry.physicallyPluggedIn
        self.acPort = telemetry.acPort
        self.isCharging = telemetry.isCharging
        self.batteryWatts = telemetry.batteryWatts
        self.adapterWatts = telemetry.adapterWatts
        self.systemLoadWatts = telemetry.systemLoadWatts
        self.adapterRatedWatts = telemetry.adapterRatedWatts
        self.adapterVoltageMV = telemetry.adapterVoltageMV
        self.adapterCurrentMA = telemetry.adapterCurrentMA
        self.adapterProtocol = telemetry.adapterProtocol
        self.timeRemainingMinutes = telemetry.timeRemainingMinutes
        self.minBatteryPercent = config.minBatteryPercent
        self.maxBatteryPercent = config.maxBatteryPercent
        self.normalMaxBatteryPercent = config.normalMaxBatteryPercent
        self.normalCeilingEnabled = normalCeilingEnabled
        self.normalCeilingActive = normalCeilingActive
        self.controlOff = controlOff
        self.cycleTransition = cycleTransition
        self.clamshellKeepAwake = config.clamshellKeepAwake
        self.sleepDisabledActive = sleepDisabledActive
        self.sleepGuardHeldByUs = sleepGuardHeldByUs
        self.sleepGuardError = sleepGuardError
        self.autoUpgradeEnabled = autoUpgradeEnabled
        self.autoRestoredReason = autoRestoredReason
        self.autoRestoredAtPercent = autoRestoredAtPercent
        self.autoRestoredAtISO = autoRestoredAtISO
        self.timestampISO = timestampISO
        self.designCapacityMAh = telemetry.designCapacityMAh
        self.nominalCapacityMAh = telemetry.nominalCapacityMAh
        self.rawMaxCapacityMAh = telemetry.rawMaxCapacityMAh
        self.cycleCount = telemetry.cycleCount
        let health = Self.computeBatteryHealth(
            designCapacityMAh: telemetry.designCapacityMAh,
            nominalCapacityMAh: telemetry.nominalCapacityMAh,
            rawMaxCapacityMAh: telemetry.rawMaxCapacityMAh
        )
        self.systemHealthPercent = health.systemHealthPercent
        self.rawHealthPercent = health.rawHealthPercent
    }

    // Backwards-compatible decoder so v2 frontends cleanly inspect and control legacy daemons.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.apiVersion = try c.decodeIfPresent(Int.self, forKey: .apiVersion) ?? 1
        self.daemonRunning = try c.decodeIfPresent(Bool.self, forKey: .daemonRunning) ?? true
        self.daemonBuildId = try c.decodeIfPresent(String.self, forKey: .daemonBuildId) ?? "legacy-v1"
        self.daemonSourceHash = try c.decodeIfPresent(String.self, forKey: .daemonSourceHash) ?? ""
        self.instanceId = try c.decodeIfPresent(String.self, forKey: .instanceId) ?? ""
        self.stateRev = try c.decodeIfPresent(UInt64.self, forKey: .stateRev) ?? 0
        self.blockRequested = try c.decodeIfPresent(Bool.self, forKey: .blockRequested) ?? false
        self.pendingRestore = try c.decodeIfPresent(Bool.self, forKey: .pendingRestore) ?? false
        self.adapterBlocked = try c.decodeIfPresent(Bool.self, forKey: .adapterBlocked) ?? false
        self.adapterControlAvailable = try c.decodeIfPresent(Bool.self, forKey: .adapterControlAvailable) ?? false
        self.adapterKey = try c.decodeIfPresent(String.self, forKey: .adapterKey) ?? ""
        self.adapterRawByte = try c.decodeIfPresent(UInt8.self, forKey: .adapterRawByte) ?? 0
        self.chargeInhibitAvailable = try c.decodeIfPresent(Bool.self, forKey: .chargeInhibitAvailable) ?? false
        self.chargeInhibited = try c.decodeIfPresent(Bool.self, forKey: .chargeInhibited) ?? false
        self.chargeInhibitKey = try c.decodeIfPresent(String.self, forKey: .chargeInhibitKey) ?? ""
        self.chargeTargetActive = try c.decodeIfPresent(Bool.self, forKey: .chargeTargetActive) ?? false
        if let decodedMode = try c.decodeIfPresent(ControlMode.self, forKey: .controlMode) {
            self.controlMode = decodedMode
            if let decodedPhase = try c.decodeIfPresent(CyclePhase.self, forKey: .cyclePhase) {
                self.cyclePhase = decodedPhase
            } else if decodedMode == .normal {
                self.cyclePhase = .idle
            } else if self.blockRequested {
                self.cyclePhase = .discharging
            } else if self.chargeInhibited {
                self.cyclePhase = .holding
            } else {
                self.cyclePhase = .recharging
            }
        } else if self.blockRequested {
            self.controlMode = .managed
            self.cyclePhase = .discharging
        } else if self.chargeTargetActive {
            self.controlMode = .managed
            self.cyclePhase = self.chargeInhibited ? .holding : .recharging
        } else if self.chargeInhibited {
            self.controlMode = .managed
            self.cyclePhase = .holding
        } else {
            self.controlMode = .normal
            self.cyclePhase = .idle
        }
        self.batteryPercent = try c.decodeIfPresent(Int.self, forKey: .batteryPercent) ?? -1
        self.batteryTempC = try c.decodeIfPresent(Double.self, forKey: .batteryTempC)
        self.externalConnected = try c.decodeIfPresent(Bool.self, forKey: .externalConnected) ?? false
        self.rawExternalConnected = try c.decodeIfPresent(Bool.self, forKey: .rawExternalConnected) ?? false
        self.acPort = try c.decodeIfPresent(Int.self, forKey: .acPort) ?? -1
        self.isCharging = try c.decodeIfPresent(Bool.self, forKey: .isCharging) ?? false
        self.batteryWatts = try c.decodeIfPresent(Double.self, forKey: .batteryWatts) ?? 0
        self.adapterWatts = try c.decodeIfPresent(Double.self, forKey: .adapterWatts) ?? 0
        self.systemLoadWatts = try c.decodeIfPresent(Double.self, forKey: .systemLoadWatts) ?? 0
        self.adapterRatedWatts = try c.decodeIfPresent(Int.self, forKey: .adapterRatedWatts) ?? 0
        self.adapterVoltageMV = try c.decodeIfPresent(Int.self, forKey: .adapterVoltageMV) ?? 0
        self.adapterCurrentMA = try c.decodeIfPresent(Int.self, forKey: .adapterCurrentMA) ?? 0
        self.adapterProtocol = try c.decodeIfPresent(String.self, forKey: .adapterProtocol) ?? ""
        self.timeRemainingMinutes = try c.decodeIfPresent(Int.self, forKey: .timeRemainingMinutes) ?? -1
        self.acPresentFlag = try c.decodeIfPresent(Bool.self, forKey: .acPresentFlag) ?? false
        self.physicallyPluggedIn = try c.decodeIfPresent(Bool.self, forKey: .physicallyPluggedIn) ?? (
            self.externalConnected || self.rawExternalConnected || self.acPresentFlag || self.acPort > 0
        )
        self.minBatteryPercent = try c.decodeIfPresent(Int.self, forKey: .minBatteryPercent) ?? AppConstants.defaultMinBatteryPercent
        self.maxBatteryPercent = try c.decodeIfPresent(Int.self, forKey: .maxBatteryPercent) ?? 100
        let defaultNormalMax = (self.apiVersion < 2) ? 100 : AppConstants.defaultNormalMaxBatteryPercent
        self.normalMaxBatteryPercent = try c.decodeIfPresent(Int.self, forKey: .normalMaxBatteryPercent) ?? defaultNormalMax
        self.normalCeilingEnabled = try c.decodeIfPresent(Bool.self, forKey: .normalCeilingEnabled) ?? false
        self.normalCeilingActive = try c.decodeIfPresent(Bool.self, forKey: .normalCeilingActive) ?? false
        self.controlOff = try c.decodeIfPresent(Bool.self, forKey: .controlOff) ?? false
        self.cycleTransition = try c.decodeIfPresent(String.self, forKey: .cycleTransition)
        self.ceilingMode = try c.decodeIfPresent(String.self, forKey: .ceilingMode) ?? Self.computeCeilingMode(
            maxBatteryPercent: self.maxBatteryPercent,
            chargeInhibitAvailable: self.chargeInhibitAvailable
        )
        self.clamshellKeepAwake = try c.decodeIfPresent(Bool.self, forKey: .clamshellKeepAwake) ?? false
        self.sleepDisabledActive = try c.decodeIfPresent(Bool.self, forKey: .sleepDisabledActive) ?? false
        self.sleepGuardHeldByUs = try c.decodeIfPresent(Bool.self, forKey: .sleepGuardHeldByUs) ?? false
        self.sleepGuardError = try c.decodeIfPresent(String.self, forKey: .sleepGuardError)
        self.autoUpgradeEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoUpgradeEnabled) ?? false
        self.autoRestoredReason = try c.decodeIfPresent(String.self, forKey: .autoRestoredReason)
        self.autoRestoredAtPercent = try c.decodeIfPresent(Int.self, forKey: .autoRestoredAtPercent)
        self.autoRestoredAtISO = try c.decodeIfPresent(String.self, forKey: .autoRestoredAtISO)
        self.timestampISO = try c.decodeIfPresent(String.self, forKey: .timestampISO) ?? ""
        self.designCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .designCapacityMAh)
        self.nominalCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .nominalCapacityMAh)
        self.rawMaxCapacityMAh = try c.decodeIfPresent(Int.self, forKey: .rawMaxCapacityMAh)
        self.cycleCount = try c.decodeIfPresent(Int.self, forKey: .cycleCount)
        let computed = Self.computeBatteryHealth(
            designCapacityMAh: self.designCapacityMAh,
            nominalCapacityMAh: self.nominalCapacityMAh,
            rawMaxCapacityMAh: self.rawMaxCapacityMAh
        )
        self.systemHealthPercent = try c.decodeIfPresent(Int.self, forKey: .systemHealthPercent) ?? computed.systemHealthPercent
        self.rawHealthPercent = try c.decodeIfPresent(Double.self, forKey: .rawHealthPercent) ?? computed.rawHealthPercent
    }

    public var isPhysicallyPluggedInHint: Bool {
        return physicallyPluggedIn || externalConnected || rawExternalConnected || acPresentFlag || acPort > 0
    }

    public var displayControlMode: DisplayControlMode {
        if controlMode == .managed {
            return .managed
        }
        if controlOff {
            return .off
        }
        if normalCeilingEnabled && normalMaxBatteryPercent < 100 {
            return .normalCeiling
        }
        return .full
    }

    public var isEffectivelyCharging: Bool {
        if adapterBlocked || chargeInhibited || !isPhysicallyPluggedInHint || batteryWatts < -0.5 {
            return false
        }
        return isCharging || batteryWatts > 0.5
    }

    public var physicalPowerFlow: PhysicalPowerFlow {
        if adapterBlocked || batteryWatts <= -0.05 {
            return .dischargingOrBlocked
        }
        if isEffectivelyCharging || (isPhysicallyPluggedInHint && !(controlMode == .managed && cyclePhase == .discharging)) {
            return .chargingOrHoldingAC
        }
        return .dischargingOrBlocked
    }

    public var clamshellSleepDisplayState: ClamshellSleepDisplayState {
        if sleepDisabledActive {
            if sleepGuardHeldByUs {
                return .activeManaged
            }
            return clamshellKeepAwake ? .activeExternalManagedOn : .activeExternalUnmanaged
        }
        return clamshellKeepAwake ? .standbyManaged : .offUnmanaged
    }

    public func localizedClamshellBadge(lang: IPCLanguage) -> String {
        switch clamshellSleepDisplayState {
        case .activeManaged:
            return lang == .zh ? "已生效 · 本机托管" : "Active · Managed"
        case .activeExternalManagedOn:
            return lang == .zh ? "已生效 · 外部常驻" : "Active · External"
        case .activeExternalUnmanaged:
            return lang == .zh ? "已生效 · 外部开启" : "Active · External"
        case .standbyManaged:
            return lang == .zh ? "待命 · 本机托管" : "Standby · Managed"
        case .offUnmanaged:
            return lang == .zh ? "未开启 · 未托管" : "Off · Unmanaged"
        }
    }

    public func localizedClamshellDetail(lang: IPCLanguage) -> String {
        switch clamshellSleepDisplayState {
        case .activeManaged:
            return lang == .zh
                ? "已生效 · 本服务全天候托管中（关闭开关或退出服务后自动还原系统休眠）"
                : "Active · Managed 24/7 by MacDischarge (restores when turned off or on exit)"
        case .activeExternalManagedOn:
            return lang == .zh
                ? "已生效 · 外部已开启（本服务全天候托管已开，不覆盖外部设置）"
                : "Active · External owner (24/7 managed toggle on, non-clobbering)"
        case .activeExternalUnmanaged:
            return lang == .zh
                ? "已生效 · 外部开启（未由本服务托管）"
                : "Active · External owner (not managed by MacDischarge)"
        case .standbyManaged:
            return lang == .zh
                ? "当前未生效 · 已开启全天候托管（因高温保护、外部恢复休眠或异常待恢复而暂缓）"
                : "Standby · 24/7 keep-awake enabled (paused by thermal guard, external sleep restore, or pending retry)"
        case .offUnmanaged:
            return lang == .zh
                ? "未开启 · 未托管（合盖正常休眠）"
                : "Off · Unmanaged (normal lid sleep)"
        }
    }
}

public struct IPCRequest: Codable {
    public var command: String
    public var enabled: Bool?
    public var controlMode: ControlMode?
    public var minBatteryPercent: Int?
    public var maxBatteryPercent: Int?
    public var normalMaxBatteryPercent: Int?
    public var normalCeilingEnabled: Bool?
    public var clamshellKeepAwake: Bool?
    public var expectedInstanceId: String?
    public var expectedStateRev: UInt64?
    public var handoffTTLSeconds: Int?
    public var noLaunch: Bool?

    public init(
        command: String,
        enabled: Bool? = nil,
        controlMode: ControlMode? = nil,
        minBatteryPercent: Int? = nil,
        maxBatteryPercent: Int? = nil,
        normalMaxBatteryPercent: Int? = nil,
        normalCeilingEnabled: Bool? = nil,
        clamshellKeepAwake: Bool? = nil,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil,
        handoffTTLSeconds: Int? = nil,
        noLaunch: Bool? = nil
    ) {
        self.command = command
        self.enabled = enabled
        self.controlMode = controlMode
        self.minBatteryPercent = minBatteryPercent
        self.maxBatteryPercent = maxBatteryPercent
        self.normalMaxBatteryPercent = normalMaxBatteryPercent
        self.normalCeilingEnabled = normalCeilingEnabled
        self.clamshellKeepAwake = clamshellKeepAwake
        self.expectedInstanceId = expectedInstanceId
        self.expectedStateRev = expectedStateRev
        self.handoffTTLSeconds = handoffTTLSeconds
        self.noLaunch = noLaunch
    }
}

public struct IPCResponse: Codable {
    public var ok: Bool
    public var apiVersion: Int?
    public var errorCode: String?
    public var error: String?
    public var message: String?
    public var currentVersion: String?
    public var remoteVersion: String?
    public var upgradedVersion: String?
    public var handshake: DaemonHandshake?
    public var status: PowerStatus?

    public init(
        ok: Bool,
        apiVersion: Int? = AppConstants.apiVersion,
        errorCode: String? = nil,
        error: String? = nil,
        message: String? = nil,
        currentVersion: String? = nil,
        remoteVersion: String? = nil,
        upgradedVersion: String? = nil,
        handshake: DaemonHandshake? = nil,
        status: PowerStatus? = nil
    ) {
        self.ok = ok
        self.apiVersion = apiVersion
        self.errorCode = errorCode
        self.error = error
        self.message = message
        self.currentVersion = currentVersion
        self.remoteVersion = remoteVersion
        self.upgradedVersion = upgradedVersion
        self.handshake = handshake
        self.status = status
    }
}

// MARK: - Structured Error Codes & EN/ZH Localization

public enum IPCLanguage: String, Codable {
    case en
    case zh

    public static func from(_ code: String) -> IPCLanguage {
        return code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("zh") ? .zh : .en
    }
}

public enum IPCErrorCode {
    // Client / transport / framing
    public static let daemonUnavailable = "daemon_unavailable"
    public static let untrustedDaemonPeer = "untrusted_daemon_peer"
    public static let socketError = "socket_error"
    public static let protocolError = "protocol_error"
    public static let invalidRequest = "invalid_request"
    public static let serverShuttingDown = "server_shutting_down"
    public static let unknownCommand = "unknown_command"
    public static let missingParameter = "missing_parameter"

    // Peer identity & code-signing authorization
    public static let peerIdentityUnverifiable = "peer_identity_unverifiable"
    public static let unauthorizedRootRequired = "unauthorized_root_required"
    public static let unauthorizedNonConsoleUser = "unauthorized_non_console_user"
    public static let unauthorizedClientBinary = "unauthorized_client_binary"
    public static let unauthorizedClientAllowlistMissing = "unauthorized_client_allowlist_missing"

    // Controller / safety bounds
    public static let batteryUnknown = "battery_unknown"
    public static let batteryBelowFloor = "battery_below_floor"
    public static let batteryAtOrAboveCeiling = "battery_at_or_above_ceiling"
    public static let invalidBatteryRange = "invalid_battery_range"
    public static let invalidNormalMaxPercent = "invalid_normal_max_percent"
    public static let staleStateRevision = "stale_state_revision"
    public static let instanceMismatch = "instance_mismatch"
    public static let lifecycleFrozen = "lifecycle_frozen"
    public static let pendingRestoreInProgress = "pending_restore_in_progress"
    public static let restoreVerificationFailed = "restore_verification_failed"
    public static let thermalLockout = "thermal_lockout"

    // Hardware / AppleSMC / SleepGuard
    public static let smcOpenFailed = "smc_open_failed"
    public static let adapterControlUnsupported = "adapter_control_unsupported"
    public static let chargeInhibitUnsupported = "charge_inhibit_unsupported"
    public static let privilegeRequired = "privilege_required"
    public static let smcReadbackMismatch = "smc_readback_mismatch"
    public static let smcChargeInhibitReadbackMismatch = "smc_charge_inhibit_readback_mismatch"
    public static let smcWriteFailed = "smc_write_failed"
    public static let sleepGuardFailed = "sleep_guard_failed"
    public static let sleepGuardTimedOut = "sleep_guard_timed_out"
    public static let sleepGuardReadFailed = "sleep_guard_read_failed"
    public static let sleepGuardReadbackMismatch = "sleep_guard_readback_mismatch"
    public static let sleepGuardCorruptSnapshot = "sleep_guard_corrupt_snapshot"

    // Self-upgrade
    public static let upgradeRateLimited = "upgrade_rate_limited"
    public static let upgradeUntrustedURL = "upgrade_untrusted_url"
    public static let upgradeNetworkFailed = "upgrade_network_failed"
    public static let upgradeInvalidRelease = "upgrade_invalid_release"
    public static let upgradeAssetTooLarge = "upgrade_asset_too_large"
    public static let upgradeUnsafeArchive = "upgrade_unsafe_archive"
    public static let upgradeFailed = "upgrade_failed"
}

private func ipcContainsCJK(_ text: String) -> Bool {
    for scalar in text.unicodeScalars {
        let v = scalar.value
        if (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x3000...0x303F).contains(v)
            || (0xFF00...0xFFEF).contains(v) {
            return true
        }
    }
    return false
}

public func localizedErrorMessage(code: String?, fallback: String?, lang: IPCLanguage) -> String {
    if let code = code, !code.isEmpty {
        switch code {
        case IPCErrorCode.daemonUnavailable:
            return lang == .zh
                ? "后台保护服务未运行（请执行 sudo ./scripts/install.sh 启动）"
                : "Background daemon service is not running (run sudo ./scripts/install.sh to start)."
        case IPCErrorCode.untrustedDaemonPeer:
            return lang == .zh
                ? "已拒绝连接：Unix 套接字不属于受信任的 root 守护进程"
                : "Connection refused: Unix socket is not owned by root (uid 0)."
        case IPCErrorCode.socketError:
            return lang == .zh
                ? "IPC 套接字通信失败"
                : "IPC socket communication error."
        case IPCErrorCode.protocolError:
            return lang == .zh
                ? "IPC 协议响应无效或已超时"
                : "Invalid or timed-out IPC protocol response."
        case IPCErrorCode.invalidRequest:
            return lang == .zh
                ? "请求格式无效或读取超时"
                : "Invalid request payload or read timeout."
        case IPCErrorCode.serverShuttingDown:
            return lang == .zh
                ? "后台服务正在安全关闭"
                : "Background daemon is shutting down."
        case IPCErrorCode.unknownCommand:
            return lang == .zh
                ? "不支持的控制命令"
                : "Unsupported IPC command."
        case IPCErrorCode.missingParameter:
            return lang == .zh
                ? "控制指令缺少必需参数"
                : "Required command parameter is missing."
        case IPCErrorCode.peerIdentityUnverifiable:
            return lang == .zh
                ? "无法验证客户端进程身份与代码签名"
                : "Unable to verify client process identity or code signature."
        case IPCErrorCode.unauthorizedRootRequired:
            return lang == .zh
                ? "此维护命令仅允许 root 管理员调用"
                : "This lifecycle command requires root (uid 0) privileges."
        case IPCErrorCode.unauthorizedNonConsoleUser:
            return lang == .zh
                ? "拒绝非当前桌面登录用户的连接"
                : "Access denied for non-console user."
        case IPCErrorCode.unauthorizedClientBinary:
            return lang == .zh
                ? "调用方二进制签名未在受信任白名单中（请重新运行 sudo ./scripts/install.sh）"
                : "Client binary CDHash is not in the installed allowlist (re-run sudo ./scripts/install.sh)."
        case IPCErrorCode.unauthorizedClientAllowlistMissing:
            return lang == .zh
                ? "未找到客户端签名白名单配置（请运行 sudo ./scripts/install.sh）"
                : "Client CDHash allowlist is missing or unreadable (run sudo ./scripts/install.sh)."
        case IPCErrorCode.batteryUnknown:
            return lang == .zh
                ? "当前无法读取可靠电池电量，出于安全已禁止操作"
                : "Battery percentage is unreadable; operation blocked for hardware safety."
        case IPCErrorCode.batteryBelowFloor:
            return lang == .zh
                ? "当前电量已达到或低于低电量保护下限，已安全阻止放电"
                : "Battery level is at or below the minimum safety floor; discharge blocked."
        case IPCErrorCode.batteryAtOrAboveCeiling:
            return lang == .zh
                ? "当前电量已达到或高于目标上限，无需回充"
                : "Battery level is already at or above the target upper limit."
        case IPCErrorCode.invalidBatteryRange:
            return lang == .zh
                ? "电量区间无效：要求下限 10~80%、上限 30~100% 且区间宽度 >= 20%"
                : "Invalid battery range: min must be 10–80%, max 30–100%, and (max - min) >= 20%."
        case IPCErrorCode.invalidNormalMaxPercent:
            return lang == .zh
                ? "正常充电上限无效：允许范围 50~100%（100% 表示不限充）"
                : "Invalid normal charge limit: expected 50–100% (100% disables limit)."
        case IPCErrorCode.staleStateRevision:
            return lang == .zh
                ? "状态已发生并发变更，请刷新后重试"
                : "Daemon state changed concurrently; refresh status and retry."
        case IPCErrorCode.instanceMismatch:
            return lang == .zh
                ? "后台服务实例已重启更新，请刷新后重试"
                : "Daemon instance changed; refresh status and retry."
        case IPCErrorCode.lifecycleFrozen:
            return lang == .zh
                ? "后台服务正在执行交接或停止，暂不接受新指令"
                : "Daemon is performing a lifecycle transition and is temporarily frozen."
        case IPCErrorCode.pendingRestoreInProgress:
            return lang == .zh
                ? "正在等待硬件回读确认恢复外接供电，请稍候重试"
                : "Hardware AC restoration read-back is still in progress; please wait."
        case IPCErrorCode.restoreVerificationFailed:
            return lang == .zh
                ? "未能通过硬件回读确认恢复正常供电或休眠设置"
                : "Failed to verify AC power or system sleep restoration via read-back."
        case IPCErrorCode.thermalLockout:
            return lang == .zh
                ? "电池温度过高或传感器异常，已触发过温保护（需降至 41°C 及以下方可恢复）"
                : "Thermal safety lockout active: battery temperature must cool to <= 41°C with valid sensor readings."
        case IPCErrorCode.smcOpenFailed:
            return lang == .zh
                ? "无法打开 AppleSMC 服务连接"
                : "Failed to open AppleSMC service connection."
        case IPCErrorCode.adapterControlUnsupported:
            return lang == .zh
                ? "当前 Mac 固件不支持外接电源阻断控制键（CHIE/CH0I/CH0J）"
                : "This Mac firmware does not support AC adapter block keys (CHIE/CH0I/CH0J)."
        case IPCErrorCode.chargeInhibitUnsupported:
            return lang == .zh
                ? "当前 Mac 固件不支持直通停充键（CH0C/CH0B/CHTE）"
                : "This Mac firmware does not support charge-inhibit keys (CH0C/CH0B/CHTE)."
        case IPCErrorCode.privilegeRequired:
            return lang == .zh
                ? "修改底层 AppleSMC 电源状态需要 root 权限"
                : "Root privileges are required to modify AppleSMC power keys."
        case IPCErrorCode.smcReadbackMismatch:
            return lang == .zh
                ? "写入外电控制键后硬件回读校验不一致"
                : "AppleSMC adapter block read-back verification did not match requested state."
        case IPCErrorCode.smcChargeInhibitReadbackMismatch:
            return lang == .zh
                ? "写入停充键后硬件回读校验不一致"
                : "AppleSMC charge-inhibit read-back verification did not match requested state."
        case IPCErrorCode.smcWriteFailed:
            return lang == .zh
                ? "写入 AppleSMC 控制键失败"
                : "Failed to write AppleSMC control key."
        case IPCErrorCode.sleepGuardFailed:
            return lang == .zh
                ? "设置系统防休眠（pmset disablesleep）失败"
                : "Failed to configure system sleep guard via pmset."
        case IPCErrorCode.sleepGuardTimedOut:
            return lang == .zh
                ? "执行 pmset 设置系统防休眠超时"
                : "Timed out waiting for pmset sleep guard update."
        case IPCErrorCode.sleepGuardReadFailed:
            return lang == .zh
                ? "无法读取 IOPMrootDomain SleepDisabled 状态"
                : "Unable to read IOPMrootDomain SleepDisabled state."
        case IPCErrorCode.sleepGuardReadbackMismatch:
            return lang == .zh
                ? "系统 SleepDisabled 回读校验不一致"
                : "System SleepDisabled read-back did not match expected state."
        case IPCErrorCode.sleepGuardCorruptSnapshot:
            return lang == .zh
                ? "休眠快照文件已损坏，已保留现场以防覆盖系统休眠设置"
                : "Sleep snapshot file is corrupt; preserved without clobbering system sleep settings."
        case IPCErrorCode.upgradeRateLimited:
            return lang == .zh
                ? "GitHub API 请求受限，请稍后再试"
                : "GitHub API rate limit reached; please try again later."
        case IPCErrorCode.upgradeUntrustedURL:
            return lang == .zh
                ? "已拒绝不受信任的更新地址（仅允许固定 GitHub HTTPS 域名）"
                : "Rejected untrusted update URL (only pinned GitHub HTTPS hosts are allowed)."
        case IPCErrorCode.upgradeNetworkFailed:
            return lang == .zh
                ? "连接 GitHub Releases 下载更新失败，请检查网络连接"
                : "Failed to reach GitHub Releases for update download."
        case IPCErrorCode.upgradeInvalidRelease:
            return lang == .zh
                ? "GitHub Release 元数据无效或缺少 arm64 安装包"
                : "Invalid GitHub Release metadata or missing arm64 archive asset."
        case IPCErrorCode.upgradeAssetTooLarge:
            return lang == .zh
                ? "升级安装包体积超出安全上限（最大 50 MiB）"
                : "Release archive exceeds the maximum allowed size limit (50 MiB)."
        case IPCErrorCode.upgradeUnsafeArchive:
            return lang == .zh
                ? "升级归档文件或代码签名安全校验未通过"
                : "Release archive or code signature failed security validation."
        case IPCErrorCode.upgradeFailed:
            return lang == .zh
                ? "后台服务升级失败"
                : "Background daemon upgrade failed."
        default:
            break
        }
    }

    if let fb = fallback?.trimmingCharacters(in: .whitespacesAndNewlines), !fb.isEmpty {
        if lang == .en && ipcContainsCJK(fb) {
            return "Operation failed."
        }
        return fb
    }
    return lang == .zh ? "操作失败" : "Operation failed."
}

public func localizedErrorMessage(code: String?, fallback: String?, lang: String) -> String {
    return localizedErrorMessage(code: code, fallback: fallback, lang: IPCLanguage.from(lang))
}
