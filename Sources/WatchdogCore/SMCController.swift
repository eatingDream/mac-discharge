import CSMCBridge
import Foundation
import IPCProtocol

public enum HardwarePowerError: Error, LocalizedError {
    case smcOpenFailed(Int32)
    case adapterControlUnsupported
    case chargeInhibitUnsupported
    case privilegeRequired
    case smcReadbackMismatch(expectedBlocked: Bool)
    case smcChargeInhibitReadbackMismatch(expectedInhibited: Bool)
    case smcWriteFailed(kr: Int32, smcRes: Int32)

    public var errorCode: String {
        switch self {
        case .smcOpenFailed:
            return IPCErrorCode.smcOpenFailed
        case .adapterControlUnsupported:
            return IPCErrorCode.adapterControlUnsupported
        case .chargeInhibitUnsupported:
            return IPCErrorCode.chargeInhibitUnsupported
        case .privilegeRequired:
            return IPCErrorCode.privilegeRequired
        case .smcReadbackMismatch:
            return IPCErrorCode.smcReadbackMismatch
        case .smcChargeInhibitReadbackMismatch:
            return IPCErrorCode.smcChargeInhibitReadbackMismatch
        case .smcWriteFailed:
            return IPCErrorCode.smcWriteFailed
        }
    }

    public var errorDescription: String? {
        switch self {
        case .smcOpenFailed(let kr):
            return String(format: "Failed to open AppleSMC connection (0x%08x)", kr)
        case .adapterControlUnsupported:
            return "This Mac firmware does not support AC adapter block keys (CHIE/CH0I/CH0J unavailable)"
        case .chargeInhibitUnsupported:
            return "This Mac firmware does not support charge-inhibit keys (CH0C/CH0B/CHTE unavailable)"
        case .privilegeRequired:
            return "Root privileges are required to modify AppleSMC power keys"
        case .smcReadbackMismatch(let expected):
            return expected
                ? "AppleSMC adapter block read-back did not confirm blocked state"
                : "AppleSMC adapter restore read-back did not confirm unblocked state (retrying)"
        case .smcChargeInhibitReadbackMismatch(let expected):
            return expected
                ? "AppleSMC charge-inhibit read-back did not confirm inhibited state"
                : "AppleSMC charge-inhibit read-back did not confirm restored state"
        case .smcWriteFailed(let kr, let res):
            return String(format: "AppleSMC write failed (kr=0x%08x, smcRes=%d)", kr, res)
        }
    }
}

public protocol HardwarePowerBackend {
    func readTelemetry() -> PowerTelemetry
    func setAdapterBlocked(_ blocked: Bool) throws
    func setChargeInhibited(_ inhibited: Bool) throws
    func currentBootUUID() -> String?
}

public final class LiveSMCHardwareBackend: HardwarePowerBackend {
    private var handle: smc_handle_t = 0
    private let lock = NSLock()

    public init() throws {
        var h: smc_handle_t = 0
        let rc = smc_open(&h)
        if rc != 0 {
            throw HardwarePowerError.smcOpenFailed(Int32(rc))
        }
        self.handle = h
    }

    deinit {
        lock.lock()
        if handle != 0 {
            smc_close(handle)
            handle = 0
        }
        lock.unlock()
    }

    public func readTelemetry() -> PowerTelemetry {
        lock.lock()
        defer { lock.unlock() }

        var raw = smc_telemetry_t()
        _ = smc_read_telemetry(handle, &raw)

        let keyStr = withUnsafeBytes(of: &raw.adapter_key) { ptr -> String in
            let bytes = ptr.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        let inhibitKeyStr = withUnsafeBytes(of: &raw.charge_inhibit_key) { ptr -> String in
            let bytes = ptr.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        let protoStr = withUnsafeBytes(of: &raw.adapter_protocol) { ptr -> String in
            let bytes = ptr.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }

        return PowerTelemetry(
            smcAvailable: raw.smc_available,
            adapterControlAvailable: raw.adapter_control_available,
            adapterKey: keyStr,
            adapterRawByte: raw.adapter_raw_byte,
            adapterBlocked: raw.adapter_blocked,
            chargeInhibitAvailable: raw.charge_inhibit_available,
            chargeInhibited: raw.charge_inhibited,
            chargeInhibitKey: inhibitKeyStr,
            batteryPercent: Int(raw.battery_percent),
            externalConnected: raw.external_connected,
            rawExternalConnected: raw.raw_external_connected,
            acPresentFlag: raw.ac_present_flag,
            physicallyPluggedIn: raw.physically_plugged_in,
            acPort: Int(raw.ac_port),
            isCharging: raw.is_charging,
            batteryWatts: raw.battery_watts,
            adapterWatts: raw.adapter_watts,
            systemLoadWatts: raw.system_load_watts,
            adapterRatedWatts: Int(raw.adapter_rated_watts),
            adapterVoltageMV: Int(raw.adapter_voltage_mv),
            adapterCurrentMA: Int(raw.adapter_current_ma),
            adapterProtocol: protoStr,
            timeRemainingMinutes: Int(raw.time_remaining_minutes),
            batteryVoltageMV: Int(raw.battery_voltage_mv),
            batteryAmperageMA: Int(raw.battery_amperage_ma),
            batteryTempC: raw.battery_temp_valid ? raw.battery_temp_c : nil,
            batteryTempValid: raw.battery_temp_valid,
            batteryTempFault: raw.battery_temp_fault,
            clamshellClosed: raw.clamshell_closed,
            designCapacityMAh: raw.design_capacity_mah > 0 ? Int(raw.design_capacity_mah) : nil,
            nominalCapacityMAh: raw.nominal_capacity_mah > 0 ? Int(raw.nominal_capacity_mah) : nil,
            rawMaxCapacityMAh: raw.raw_max_capacity_mah > 0 ? Int(raw.raw_max_capacity_mah) : nil,
            cycleCount: raw.cycle_count >= 0 ? Int(raw.cycle_count) : nil
        )
    }

    public func setAdapterBlocked(_ blocked: Bool) throws {
        lock.lock()
        defer { lock.unlock() }

        var usedKey = [CChar](repeating: 0, count: 5)
        var kr: Int32 = 0
        var smcRes: Int32 = 0
        let rc = smc_write_adapter_blocked(handle, blocked, &usedKey, &kr, &smcRes)
        if rc == 0 {
            return
        }
        if rc == -4 {
            throw HardwarePowerError.smcReadbackMismatch(expectedBlocked: blocked)
        }
        if kr == Int32(bitPattern: 0xe00002c1) {
            throw HardwarePowerError.privilegeRequired
        }
        if kr == Int32(bitPattern: 0xe00002f0) {
            throw HardwarePowerError.adapterControlUnsupported
        }
        throw HardwarePowerError.smcWriteFailed(kr: kr, smcRes: smcRes)
    }

    public func setChargeInhibited(_ inhibited: Bool) throws {
        lock.lock()
        defer { lock.unlock() }

        var usedKey = [CChar](repeating: 0, count: 5)
        var kr: Int32 = 0
        var smcRes: Int32 = 0
        let rc = smc_write_charge_inhibited(handle, inhibited, &usedKey, &kr, &smcRes)
        if rc == 0 {
            return
        }
        if rc == -4 {
            throw HardwarePowerError.smcChargeInhibitReadbackMismatch(expectedInhibited: inhibited)
        }
        if kr == Int32(bitPattern: 0xe00002c1) {
            throw HardwarePowerError.privilegeRequired
        }
        if kr == Int32(bitPattern: 0xe00002f0) {
            throw HardwarePowerError.chargeInhibitUnsupported
        }
        throw HardwarePowerError.smcWriteFailed(kr: kr, smcRes: smcRes)
    }

    public func currentBootUUID() -> String? {
        var buf = [CChar](repeating: 0, count: 128)
        guard smc_get_boot_uuid(&buf, buf.count) else {
            return nil
        }
        return String(cString: buf)
    }
}
