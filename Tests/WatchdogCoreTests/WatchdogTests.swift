import Darwin
import Dispatch
import Foundation
import IPCProtocol
import WatchdogCore

#if canImport(XCTest)
import XCTest

private func check(
    _ condition: @autoclosure () -> Bool,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertTrue(condition(), message, file: file, line: line)
}
#elseif canImport(Testing)
import Testing

private func check(
    _ condition: @autoclosure () -> Bool,
    _ message: String = "",
    sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(condition(), Comment(rawValue: message), sourceLocation: sourceLocation)
}
#endif

private func hasCJK(_ text: String) -> Bool {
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

// MARK: - Test Doubles

private final class MockHardware: HardwarePowerBackend {
    private let stateLock = NSLock()
    var telemetry = PowerTelemetry(
        smcAvailable: true,
        adapterControlAvailable: true,
        adapterKey: "CHIE",
        adapterRawByte: 0x00,
        adapterBlocked: false,
        chargeInhibitAvailable: false,
        chargeInhibited: false,
        chargeInhibitKey: "",
        batteryPercent: 75,
        externalConnected: true,
        rawExternalConnected: true,
        acPresentFlag: true,
        acPort: 1,
        isCharging: true,
        batteryWatts: 30.0,
        adapterWatts: 45.0,
        systemLoadWatts: 15.0,
        adapterRatedWatts: 65,
        batteryTempC: 28.5,
        batteryTempValid: true,
        batteryTempFault: false,
        clamshellClosed: false
    )
    var bootUUID: String? = "BOOT-UUID-AAA"
    var readCount: Int = 0
    var onNextRead: (() -> Void)?
    var writeHistory: [Bool] = []
    var inhibitHistory: [Bool] = []
    var failAllWrites = false
    var failNextRestore = false
    var failNextBlockAmbiguously = false
    var silentReadbackMismatchOnRestore = false
    var failNextInhibitClear = false

    func readTelemetry() -> PowerTelemetry {
        stateLock.lock()
        defer { stateLock.unlock() }
        readCount += 1
        let sample = telemetry
        let hook = onNextRead
        onNextRead = nil
        hook?()
        return sample
    }

    func currentBootUUID() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return bootUUID
    }

    func setAdapterBlocked(_ blocked: Bool) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        if failAllWrites {
            throw HardwarePowerError.privilegeRequired
        }
        if blocked && failNextBlockAmbiguously {
            failNextBlockAmbiguously = false
            telemetry.adapterBlocked = true
            telemetry.adapterRawByte = 0x08
            throw HardwarePowerError.smcReadbackMismatch(expectedBlocked: true)
        }
        if !blocked && failNextRestore {
            failNextRestore = false
            throw HardwarePowerError.smcReadbackMismatch(expectedBlocked: false)
        }
        writeHistory.append(blocked)
        if !blocked && silentReadbackMismatchOnRestore {
            silentReadbackMismatchOnRestore = false
            return
        }
        telemetry.adapterBlocked = blocked
        telemetry.adapterRawByte = blocked ? 0x08 : 0x00
        telemetry.externalConnected = !blocked && telemetry.physicallyPluggedIn
        telemetry.isCharging = !blocked && !telemetry.chargeInhibited && telemetry.physicallyPluggedIn
        telemetry.adapterWatts = (blocked || !telemetry.physicallyPluggedIn) ? 0.0 : 45.0
        telemetry.batteryWatts = (blocked || !telemetry.physicallyPluggedIn) ? -18.0 : 30.0
    }

    func setChargeInhibited(_ inhibited: Bool) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard telemetry.chargeInhibitAvailable else {
            throw HardwarePowerError.chargeInhibitUnsupported
        }
        if !inhibited && failNextInhibitClear {
            failNextInhibitClear = false
            throw HardwarePowerError.smcChargeInhibitReadbackMismatch(expectedInhibited: false)
        }
        inhibitHistory.append(inhibited)
        telemetry.chargeInhibited = inhibited
        telemetry.isCharging = !inhibited && !telemetry.adapterBlocked && telemetry.physicallyPluggedIn
    }
}

private final class MockSleepBackend: SleepSettingBackend {
    private let lock = NSLock()
    var sleepDisabled: Bool = false
    var failRead = false
    var failNextSet = false
    var ignoreNextSet = false
    var setDelaySeconds: TimeInterval = 0
    var writeHistory: [Bool] = []

    func readSleepDisabled() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        if failRead { return nil }
        return sleepDisabled
    }

    func setSleepDisabled(_ disabled: Bool) throws {
        lock.lock()
        let delay = setDelaySeconds
        if failNextSet {
            failNextSet = false
            lock.unlock()
            throw SleepGuardError.pmsetFailed(1, "simulated pmset failure")
        }
        if ignoreNextSet {
            ignoreNextSet = false
            lock.unlock()
            return
        }
        writeHistory.append(disabled)
        lock.unlock()

        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }

        lock.lock()
        sleepDisabled = disabled
        lock.unlock()
    }
}

private final class InMemoryConfigStore: ConfigStoreProtocol {
    var cfg: AppConfig
    var failNextSave = false
    init(_ cfg: AppConfig = AppConfig()) { self.cfg = cfg }
    func load() -> AppConfig { return cfg }
    func save(_ config: AppConfig) throws {
        if failNextSave {
            failNextSave = false
            throw NSError(domain: "TestConfigStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "simulated save error"])
        }
        self.cfg = config
    }
}

private final class InMemoryHandoffStore: HandoffStoreProtocol {
    var stored: UpgradeHandoffState?
    var corrupt = false
    func write(_ state: UpgradeHandoffState) throws { stored = state; corrupt = false }
    func consume() -> (state: UpgradeHandoffState?, hadCorruptFile: Bool) {
        let out = (stored, corrupt)
        stored = nil
        corrupt = false
        return out
    }
    func clear() { stored = nil; corrupt = false }
}

private final class MockReleaseTransport: ReleaseTransport {
    var handlers: [(URL) -> Result<(Data, Int), Error>] = []
    var fetchHandler: ((URL, [String: String], Int) throws -> (Data, Int))?
    var downloadHandler: ((URL, URL, Int) throws -> Int)?

    func fetchData(from url: URL, headers: [String: String], maxBytes: Int) throws -> (data: Data, statusCode: Int) {
        if let h = fetchHandler {
            return try h(url, headers, maxBytes)
        }
        throw ReleaseUpdaterError.transportFailed("unmocked fetchData for \(url.absoluteString)")
    }

    func downloadFile(from url: URL, to destinationURL: URL, maxBytes: Int) throws -> Int {
        if let h = downloadHandler {
            return try h(url, destinationURL, maxBytes)
        }
        throw ReleaseUpdaterError.transportFailed("unmocked downloadFile for \(url.absoluteString)")
    }
}

// MARK: - Shared Verification Cases

private enum WatchdogTestCases {
    static func enableBlockingAndAutoReapply() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        ctrl.startup()
        let st = try ctrl.setEnabled(true)
        check(st.adapterBlocked && st.blockRequested && st.controlMode == .managed && st.cyclePhase == .discharging, "should block adapter")

        hw.telemetry.adapterBlocked = false
        hw.telemetry.adapterRawByte = 0x00
        check(ctrl.reconcileTick() == .reappliedBlock, "should reapply block after replug/wake reset")
        check(hw.telemetry.adapterBlocked == true, "hardware should be re-blocked")
    }

    static func lowBatteryFloorAndUnknownBatteryFailSafe() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 100, clamshellKeepAwake: false)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        _ = try ctrl.setEnabled(true)
        hw.telemetry.batteryPercent = 20
        check(ctrl.reconcileTick() == .autoRestoredLowBattery(percent: 20), "should restore at 20%")
        check(!ctrl.status().adapterBlocked && !ctrl.status().blockRequested, "should stay restored")
        check(ctrl.status().controlMode == .managed && ctrl.status().cyclePhase == .recharging && ctrl.status().chargeTargetActive && ctrl.status().ceilingMode == "full", "max=100 enters managed/recharging with derived chargeTargetActive")

        hw.telemetry.batteryPercent = -1
        var threwUnknown = false
        do { _ = try ctrl.setEnabled(true) } catch ControllerError.batteryUnknown { threwUnknown = true }
        check(threwUnknown, "must refuse enabling when battery is unknown")

        hw.telemetry.batteryPercent = 60
        _ = try ctrl.setEnabled(true)
        hw.telemetry.batteryPercent = -1
        check(ctrl.reconcileTick() == .autoRestoredUnknownBattery, "must auto-restore when battery becomes unknown")
        check(!hw.telemetry.adapterBlocked && ctrl.status().cyclePhase == .recharging, "adapter must be restored")
    }

    static func clamshellFailedRestoreRetainsSleepGuard() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }

        let sg = SleepGuard(backend: sb, snapshotPath: snap)
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: sg,
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        _ = try ctrl.setEnabled(true)
        check(sg.isHeld && sg.ownsSleepDisabled && sb.sleepDisabled == true, "clamshell SleepGuard should be held while blocking")

        hw.silentReadbackMismatchOnRestore = true
        var threw = false
        do { _ = try ctrl.setEnabled(false) } catch { threw = true }
        check(threw, "off must report error on silent read-back mismatch")
        check(ctrl.status().pendingRestore == true, "must enter pendingRestore on silent read-back mismatch")
        check(sg.isHeld && sb.sleepDisabled == true, "SleepGuard MUST remain held while pendingRestore is true")

        check(ctrl.reconcileTick() == .restoredPending, "tick must retry and confirm restore")
        check(ctrl.status().pendingRestore == false && !hw.telemetry.adapterBlocked, "pendingRestore must clear")
        check(sg.isHeld && sb.sleepDisabled == true, "24/7 clamshellKeepAwake stays held after AC restore confirmed")

        // Turning clamshellKeepAwake off while AC restore is still pending MUST keep SleepGuard held until AC unblock succeeds.
        _ = try ctrl.setEnabled(true)
        hw.failNextRestore = true
        hw.telemetry.batteryPercent = 20
        _ = ctrl.reconcileTick()
        check(ctrl.status().pendingRestore == true, "failed low-battery restore must enter pendingRestore")
        check(sg.isHeld && sb.sleepDisabled == true, "SleepGuard MUST stay held until low-battery restore succeeds")
        _ = try ctrl.updateConfig(clamshellKeepAwake: false)
        check(ctrl.status().pendingRestore == false && !hw.telemetry.adapterBlocked, "retry restores AC")
        check(!sg.isHeld && sb.sleepDisabled == false, "SleepGuard released after AC restore confirmed with toggle off")
    }

    static func ambiguousBlockFailureAndStartupUnreadableAdapter() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        hw.failNextBlockAmbiguously = true
        hw.failNextRestore = true
        var threw = false
        do { _ = try ctrl.setEnabled(true) } catch { threw = true }
        check(threw, "ambiguous block must throw")
        check(ctrl.status().pendingRestore == true, "ambiguous block failure must enter pendingRestore")
        check(sb.sleepDisabled == true, "SleepGuard must remain held while pendingRestore")
        check(ctrl.reconcileTick() == .restoredPending, "reconcile recovers ambiguous block")
        check(!hw.telemetry.adapterBlocked && sb.sleepDisabled == true, "AC recovered cleanly while 24/7 clamshellKeepAwake remains held")
        _ = try ctrl.updateConfig(clamshellKeepAwake: false)
        check(sb.sleepDisabled == false, "turning clamshellKeepAwake off releases SleepGuard cleanly")

        hw.telemetry.adapterControlAvailable = false
        hw.telemetry.adapterBlocked = true
        let ctrl2 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        ctrl2.startup()
        check(ctrl2.status().pendingRestore == true, "unreadable startup adapter state must enter pendingRestore")
        hw.telemetry.adapterControlAvailable = true
        check(ctrl2.reconcileTick() == .restoredPending, "reconcile clears pendingRestore once readable & unblocked")
        check(!ctrl2.status().pendingRestore && !hw.telemetry.adapterBlocked, "startup recovery confirmed")
    }

    static func monotonicUpgradeHandoffLifecycle() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let handoff = InMemoryHandoffStore()
        let rtStore = InMemoryRuntimeStateStore()
        var fakeUptime: TimeInterval = 1000.0

        let oldDaemon = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: handoff,
            runtimeStateStore: rtStore,
            uptimeProvider: { fakeUptime }
        )
        _ = try oldDaemon.setEnabled(true)
        _ = try oldDaemon.prepareForUpgrade(ttlSeconds: 30)
        oldDaemon.shutdown()
        check(hw.telemetry.adapterBlocked == true, "armed upgrade shutdown must NOT flicker CHIE=0x00")

        fakeUptime += 5.0
        let newDaemon = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: handoff,
            runtimeStateStore: rtStore,
            uptimeProvider: { fakeUptime }
        )
        newDaemon.startup()
        check(newDaemon.status().blockRequested == true && hw.telemetry.adapterBlocked == true, "valid handoff continues blocking")

        _ = try newDaemon.prepareForUpgrade(ttlSeconds: 30)
        _ = try newDaemon.setEnabled(false)
        check(handoff.stored == nil && !hw.telemetry.adapterBlocked, "off must cancel armed handoff and restore AC")
        newDaemon.shutdown()
        let postOffDaemon = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: handoff,
            runtimeStateStore: rtStore,
            uptimeProvider: { fakeUptime }
        )
        postOffDaemon.startup()
        check(!postOffDaemon.status().blockRequested && !hw.telemetry.adapterBlocked, "new daemon must NOT re-block after off cancelled handoff")

        _ = try postOffDaemon.setEnabled(true)
        _ = try postOffDaemon.prepareForUpgrade(ttlSeconds: 10)
        var threwFrozen = false
        do { _ = try postOffDaemon.updateConfig(minBatteryPercent: 25) } catch ControllerError.lifecycleFrozen { threwFrozen = true }
        check(threwFrozen, "frozen during active handoff")

        fakeUptime += 15.0
        _ = postOffDaemon.reconcileTick()
        let updatedAfterExpiry = try postOffDaemon.updateConfig(minBatteryPercent: 25)
        check(updatedAfterExpiry.minBatteryPercent == 25, "expired handoff must auto-unfreeze in reconcileTick")

        _ = try postOffDaemon.prepareForUpgrade(ttlSeconds: 10)
        fakeUptime += 15.0
        postOffDaemon.shutdown()
        check(!hw.telemetry.adapterBlocked, "shutdown after expired handoff must restore AC")

        let d4 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: handoff,
            runtimeStateStore: InMemoryRuntimeStateStore(),
            uptimeProvider: { fakeUptime }
        )
        _ = try d4.setEnabled(true)
        _ = try d4.prepareForUpgrade(ttlSeconds: 30)
        d4.shutdown()
        hw.bootUUID = "BOOT-UUID-BBB"
        let rebootDaemon = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: handoff,
            runtimeStateStore: InMemoryRuntimeStateStore(),
            uptimeProvider: { fakeUptime }
        )
        rebootDaemon.startup()
        check(!rebootDaemon.status().blockRequested && !hw.telemetry.adapterBlocked, "cold reboot without runtime_state must restore normal charging")

        hw.telemetry.adapterBlocked = true
        handoff.corrupt = true
        let corruptDaemon = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(),
            handoffStore: handoff,
            runtimeStateStore: InMemoryRuntimeStateStore(),
            uptimeProvider: { fakeUptime }
        )
        corruptDaemon.startup()
        check(!hw.telemetry.adapterBlocked, "corrupt handoff must safely restore charging")
    }

    static func rangeValidationRollbackAndCeilingModes() throws {
        // 10% minimum floor enforced
        check(AppConfig.isValidRange(min: 10, max: 30), "10..30 valid")
        check(AppConfig.isValidRange(min: 20, max: 80), "20..80 valid")
        check(AppConfig.isValidRange(min: 20, max: 100), "20..100 valid")
        check(!AppConfig.isValidRange(min: 9, max: 80), "min<10 invalid")
        check(!AppConfig.isValidRange(min: 5, max: 25), "min=5 invalid under 10% safety floor")
        check(!AppConfig.isValidRange(min: 81, max: 100), "min>80 invalid")
        check(!AppConfig.isValidRange(min: 10, max: 29), "gap<20 invalid")
        check(!AppConfig.isValidRange(min: 65, max: 80), "gap<20 invalid")

        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let cfgStore = InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 80, clamshellKeepAwake: false))

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfgStore,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )

        let revBefore = ctrl.status().stateRev
        cfgStore.failNextSave = true
        var threwSave = false
        do { _ = try ctrl.updateConfig(minBatteryPercent: 30, maxBatteryPercent: 85) } catch { threwSave = true }
        check(threwSave, "save failure must propagate")
        check(ctrl.status().minBatteryPercent == 20 && ctrl.status().maxBatteryPercent == 80, "memory config must remain unchanged on save error")
        check(ctrl.status().stateRev == revBefore, "stateRev must not bump on failed save")

        hw.telemetry.batteryPercent = 25
        var threwFloor = false
        do { _ = try ctrl.setEnabled(true, overrideMinPercent: 30) } catch ControllerError.batteryBelowFloor { threwFloor = true }
        check(threwFloor, "batteryBelowFloor thrown")
        check(ctrl.status().minBatteryPercent == 20 && cfgStore.cfg.minBatteryPercent == 20, "failed setEnabled must not persist override config")

        // Passthrough ceiling (chargeInhibitAvailable = true)
        hw.telemetry.chargeInhibitAvailable = true
        hw.telemetry.chargeInhibitKey = "CHTE"
        hw.telemetry.batteryPercent = 50
        let stOn = try ctrl.setEnabled(true)
        check(stOn.ceilingMode == "passthrough", "ceilingMode should be passthrough when chargeInhibitAvailable & max<100")

        hw.telemetry.batteryPercent = 20
        check(ctrl.reconcileTick() == .autoRestoredLowBattery(percent: 20), "hits floor at 20%")
        check(ctrl.status().chargeTargetActive == true && !hw.telemetry.adapterBlocked, "enters chargeTargetActive toward 80%")

        hw.telemetry.batteryPercent = 60
        let chargingReads = hw.readCount
        check(ctrl.reconcileTick() == .chargingToCeiling && !hw.telemetry.chargeInhibited, "charging toward ceiling")
        check(ctrl.status().batteryPercent == 60 && hw.readCount == chargingReads + 1, "stable recharge reads once")

        hw.telemetry.batteryPercent = 80
        check(ctrl.reconcileTick() == .holdingCeilingPassthrough && hw.telemetry.chargeInhibited, "engages charge-inhibit at 80%")

        check(ctrl.status().chargeInhibited && hw.readCount >= chargingReads + 3, "charge-inhibit transition publishes fresh hardware read-back")
        hw.telemetry.batteryPercent = 78
        check(ctrl.reconcileTick() == .holdingCeilingPassthrough && hw.telemetry.chargeInhibited && ctrl.status().cyclePhase == .holding, "hysteresis holds inhibit above max-3")

        hw.telemetry.batteryPercent = 77
        check(ctrl.reconcileTick() == .resumedCeilingCharge && !hw.telemetry.chargeInhibited, "releases inhibit at <= max-3")

        hw.telemetry.batteryPercent = 80
        _ = ctrl.reconcileTick()
        check(hw.telemetry.chargeInhibited == true, "re-engages inhibit at 80%")

        let stOff = try ctrl.setEnabled(false)
        check(!stOff.chargeTargetActive && !stOff.chargeInhibited && !stOff.blockRequested, "off cancels ceiling target & charge-inhibit")

        // Cycle ceiling (chargeInhibitAvailable = false)
        hw.telemetry.chargeInhibitAvailable = false
        hw.telemetry.chargeInhibitKey = ""
        hw.telemetry.batteryPercent = 50
        let stCycle = try ctrl.setEnabled(true)
        check(stCycle.ceilingMode == "cycle", "ceilingMode should be cycle when chargeInhibitAvailable == false")

        hw.telemetry.batteryPercent = 20
        check(ctrl.reconcileTick() == .autoRestoredLowBattery(percent: 20), "hits floor at 20%")
        hw.telemetry.batteryPercent = 80
        check(ctrl.reconcileTick() == .cycledToDischarge(percent: 80), "hits 80% -> auto cycles back to CHIE discharge")
        check(ctrl.status().blockRequested == true && !ctrl.status().chargeTargetActive && hw.telemetry.adapterBlocked, "back to blocking smoothly")
    }

    static func legacyFloorClampingAndWireCompatibility() throws {
        // Default AppConfig uses 20% floor
        check(AppConfig().minBatteryPercent == 20 && AppConfig().maxBatteryPercent == 95 && AppConfig().normalMaxBatteryPercent == 95, "default AppConfig uses 20/95/95")

        // Legacy < 10% persisted configs safely clamp to 10%
        let legacyZero = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"minBatteryPercent":0,"clamshellKeepAwake":true}"#.utf8))
        check(legacyZero.minBatteryPercent == 10 && legacyZero.maxBatteryPercent == 95 && legacyZero.clamshellKeepAwake && legacyZero.isValid, "legacy min=0 clamped to 10%")

        let legacyFive = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"minBatteryPercent":5,"maxBatteryPercent":25}"#.utf8))
        check(legacyFive.minBatteryPercent == 10 && legacyFive.maxBatteryPercent == 30 && legacyFive.isValid, "legacy [5,25] clamped safely to [10,30]")

        let legacyEight = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"minBatteryPercent":8,"maxBatteryPercent":80}"#.utf8))
        check(legacyEight.minBatteryPercent == 10 && legacyEight.maxBatteryPercent == 80 && legacyEight.isValid, "legacy [8,80] clamped safely to [10,80]")

        // DaemonHandshake 4-field wire compatibility
        let hs4JSON = Data(#"{"apiVersion":2,"daemonBuildId":"b1","daemonSourceHash":"h1","instanceId":"i1"}"#.utf8)
        let hs4 = try JSONDecoder().decode(DaemonHandshake.self, from: hs4JSON)
        check(hs4.apiVersion == 2 && hs4.daemonBuildId == "b1" && hs4.daemonSourceHash == "h1" && hs4.instanceId == "i1" && hs4.keepAlive == nil, "4-field DaemonHandshake decodes cleanly")

        // PowerStatus backwards-compatible decode (autoUpgradeEnabled defaults false when omitted, batteryTempC optional)
        let legacyJSON = """
        {"adapterBlocked":true,"adapterControlAvailable":true,"adapterKey":"CHIE","adapterRatedWatts":65,"adapterRawByte":8,"adapterWatts":0,"batteryPercent":85,"batteryWatts":-20,"blockRequested":true,"clamshellKeepAwake":false,"daemonRunning":true,"externalConnected":false,"isCharging":false,"minBatteryPercent":20,"rawExternalConnected":false,"acPort":1,"sleepDisabledActive":false,"sleepGuardHeldByUs":false,"systemLoadWatts":20,"timeRemainingMinutes":120,"timestampISO":"2026-11-27T00:00:00Z"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(PowerStatus.self, from: legacyJSON)
        check(decoded.apiVersion == 1 && decoded.isPhysicallyPluggedInHint && decoded.maxBatteryPercent == 100 && !decoded.autoUpgradeEnabled && decoded.batteryTempC == nil, "v2 decoder handles legacy v1 PowerStatus JSON")

        let v2TempJSON = Data(#"{"apiVersion":2,"batteryPercent":80,"batteryTempC":31.25}"#.utf8)
        let psV2 = try JSONDecoder().decode(PowerStatus.self, from: v2TempJSON)
        check(psV2.normalMaxBatteryPercent == 95 && !psV2.autoUpgradeEnabled && psV2.batteryTempC == 31.25, "v2 PowerStatus decodes batteryTempC and defaults autoUpgradeEnabled=false")

        // BuildVersion constants
        let parsedBuildVer = ReleaseVersion.parseFlexible(BuildVersion.version)
        check(parsedBuildVer != nil && parsedBuildVer! >= ReleaseVersion(major: 2, minor: 2, patch: 0) && BuildVersion.apiVersion == 2, "BuildVersion constants exposed as valid SemVer >= 2.2.0 in IPCProtocol")
        check(!decoded.controlOff && decoded.cycleTransition == nil, "legacy PowerStatus defaults controlOff=false and cycleTransition=nil")
    }

    static func ipcFramingBufferedPostNewlineAndLimits() throws {
        func makePair() -> (Int32, Int32) {
            var fds: [Int32] = [-1, -1]
            let rc = socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
            precondition(rc == 0)
            var noSigPipe: Int32 = 1
            setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fds[1], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            return (fds[0], fds[1])
        }

        // 3-prep: ensure oversized writer sees SO_NOSIGPIPE cleanly without racing close
        // 1. Two pipelined frames in a single write preserve post-'\n' bytes for the second read!
        do {
            let (rfd, wfd) = makePair()
            defer { Darwin.close(rfd) }
            let msg = Data("{\"command\":\"hello\"}\n{\"command\":\"status\"}\n".utf8)
            _ = ipcWriteAllFD(wfd, data: msg)
            Darwin.close(wfd)
            var remainder = Data()
            let f1 = ipcReadLineBuffered(rfd, remainder: &remainder, maxBytes: 65536, timeoutSec: 1.0)
            let f2 = ipcReadLineBuffered(rfd, remainder: &remainder, maxBytes: 65536, timeoutSec: 1.0)
            check(f1 == Data("{\"command\":\"hello\"}".utf8), "first pipelined frame extracted")
            check(f2 == Data("{\"command\":\"status\"}".utf8), "second pipelined frame preserved in remainder buffer")
        }

        // 2. EOF without '\n' is strictly rejected
        do {
            let (rfd, wfd) = makePair()
            defer { Darwin.close(rfd) }
            _ = ipcWriteAllFD(wfd, data: Data("{\"command\":\"ping\"}".utf8))
            Darwin.close(wfd)
            check(ipcReadLineFD(rfd, maxBytes: 65536, timeoutSec: 1.0) == nil, "EOF without newline must be rejected")
        }

        // 3. Oversized payload >= 65536 bytes without '\n' is strictly rejected
        do {
            let (rfd, wfd) = makePair()
            let writerDone = DispatchSemaphore(value: 0)
            let big = Data(repeating: 0x41, count: 65536)
            DispatchQueue.global().async {
                _ = ipcWriteAllFD(wfd, data: big)
                writerDone.signal()
            }
            check(ipcReadLineFD(rfd, maxBytes: 65536, timeoutSec: 1.0) == nil, "payload >= 65536 bytes without newline must be rejected")
            Darwin.close(rfd)
            _ = writerDone.wait(timeout: .now() + 1.0)
            Darwin.close(wfd)
        }

        // 4. Slow drip exceeding total deadline times out cleanly
        do {
            let (rfd, wfd) = makePair()
            defer { Darwin.close(rfd); Darwin.close(wfd) }
            let start = ProcessInfo.processInfo.systemUptime
            let out = ipcReadLineFD(rfd, maxBytes: 65536, timeoutSec: 0.12)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            check(out == nil && elapsed >= 0.08 && elapsed < 1.0, "deadline timeout must return nil promptly")
        }
    }

    static func coldBootLowMarginAndHoldingRecovery() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let cfg = InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 90, clamshellKeepAwake: true))

        // 1. Cold boot at batt == min + 2 (22%) shifts to recharging AND records "cold_boot_low_margin"
        let rt1 = InMemoryRuntimeStateStore(stored: RuntimeState(controlMode: .managed, cyclePhase: .discharging))
        hw.telemetry.batteryPercent = 22
        hw.telemetry.adapterBlocked = false
        let c1 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rt1
        )
        c1.startup()
        check(c1.status().controlMode == .managed && c1.status().cyclePhase == .recharging, "cold boot <= min+2 must shift to managed/recharging")
        check(c1.status().autoRestoredReason == "cold_boot_low_margin" && c1.status().autoRestoredAtPercent == 22, "cold boot low margin records cold_boot_low_margin")
        check(!hw.telemetry.adapterBlocked && sb.sleepDisabled, "CHIE=0x00 restored while 24/7 clamshellKeepAwake stays held")

        // Cold boot at batt <= min (19%) records "low_battery_floor"
        let rtFloor = InMemoryRuntimeStateStore(stored: RuntimeState(controlMode: .managed, cyclePhase: .discharging))
        hw.telemetry.batteryPercent = 19
        let cFloor = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtFloor
        )
        cFloor.startup()
        check(cFloor.status().autoRestoredReason == "low_battery_floor" && cFloor.status().autoRestoredAtPercent == 19, "cold boot <= min records low_battery_floor")

        // 2. Cold boot at batt == min + 3 (23%) resumes blocking + SleepGuard
        let rt2 = InMemoryRuntimeStateStore(stored: RuntimeState(controlMode: .managed, cyclePhase: .discharging))
        hw.telemetry.batteryPercent = 23
        let c2 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rt2
        )
        c2.startup()
        check(c2.status().controlMode == .managed && c2.status().cyclePhase == .discharging && hw.telemetry.adapterBlocked && sb.sleepDisabled, "cold boot > min+2 resumes discharging")
        _ = try c2.setMode(.normal)

        // 3. Holding hysteresis on cold boot
        hw.telemetry.chargeInhibitAvailable = true
        hw.telemetry.chargeInhibitKey = "CHTE"
        hw.telemetry.chargeInhibited = false
        hw.telemetry.batteryPercent = 89
        let rt4 = InMemoryRuntimeStateStore(stored: RuntimeState(controlMode: .managed, cyclePhase: .holding))
        let c4 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rt4
        )
        c4.startup()
        check(c4.status().cyclePhase == .holding && hw.telemetry.chargeInhibited, "cold boot holding at 89% restores chargeInhibited=true")

        hw.telemetry.batteryPercent = 87
        let rt5 = InMemoryRuntimeStateStore(stored: RuntimeState(controlMode: .managed, cyclePhase: .holding))
        let c5 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rt5
        )
        c5.startup()
        check(c5.status().cyclePhase == .recharging && !hw.telemetry.chargeInhibited, "cold boot holding at <= max-3 shifts to recharging")
    }

    static func persistedPendingRestoreAndShutdownSemantics() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }

        hw.telemetry.chargeInhibitAvailable = true
        hw.telemetry.chargeInhibitKey = "CHTE"
        hw.telemetry.adapterBlocked = true
        hw.telemetry.adapterRawByte = 0x08
        hw.telemetry.chargeInhibited = true
        let sg = SleepGuard(backend: sb, snapshotPath: snap)
        try sg.acquire()

        let handoff = InMemoryHandoffStore()
        try handoff.write(UpgradeHandoffState(bootUUID: "BOOT-UUID-AAA", blockRequested: true, uptimeDeadline: 5000.0, controlMode: .managed, cyclePhase: .discharging))
        let rt = InMemoryRuntimeStateStore(stored: RuntimeState(controlMode: .managed, cyclePhase: .discharging, pendingRestore: true))

        hw.failNextRestore = true
        hw.failNextInhibitClear = true
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: sg,
            configStore: InMemoryConfigStore(),
            handoffStore: handoff,
            runtimeStateStore: rt,
            uptimeProvider: { 1000.0 }
        )
        ctrl.startup()
        check(ctrl.status().pendingRestore && ctrl.status().cyclePhase == .recharging, "persisted pendingRestore ignores handoff and targets recharging")

        var rejOn = false, rejMode = false, rejForce = false
        do { _ = try ctrl.setEnabled(true) } catch ControllerError.pendingRestoreInProgress { rejOn = true }
        do { _ = try ctrl.setMode(.managed) } catch ControllerError.pendingRestoreInProgress { rejMode = true }
        do { _ = try ctrl.forceDischarge() } catch ControllerError.pendingRestoreInProgress { rejForce = true }
        check(rejOn && rejMode && rejForce, "all enable/managed/forceDischarge commands rejected while pendingRestore")

        sb.failRead = true
        _ = ctrl.reconcileTick()
        check(!hw.telemetry.adapterBlocked && ctrl.status().pendingRestore, "pendingRestore stays true while chargeInhibit & SleepGuard unconfirmed")
        _ = ctrl.reconcileTick()
        check(!hw.telemetry.chargeInhibited && ctrl.status().pendingRestore, "pendingRestore stays true while SleepGuard release unconfirmed")
        sb.failRead = false
        check(ctrl.reconcileTick() == .restoredPending && !ctrl.status().pendingRestore && !sb.sleepDisabled, "pendingRestore clears only after all 3 verify")

        // Corrupt runtime_state resets safely
        for badStore in [
            InMemoryRuntimeStateStore(corrupt: true),
            InMemoryRuntimeStateStore(stored: RuntimeState(version: 99, controlMode: .managed, cyclePhase: .discharging)),
            InMemoryRuntimeStateStore(stored: RuntimeState(version: 1, controlMode: .normal, cyclePhase: .discharging))
        ] {
            hw.telemetry.adapterBlocked = true
            let cBad = DischargeController(
                hardware: hw,
                sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
                configStore: InMemoryConfigStore(),
                handoffStore: InMemoryHandoffStore(),
                runtimeStateStore: badStore
            )
            cBad.startup()
            check(cBad.status().controlMode == .normal && cBad.status().cyclePhase == .idle && !hw.telemetry.adapterBlocked, "corrupt state resets to normal/idle")
        }

        // Ordinary shutdown vs restoreAndStop
        let rtClean = InMemoryRuntimeStateStore()
        let d1 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtClean
        )
        _ = try d1.setEnabled(true)
        d1.shutdown()
        check(!hw.telemetry.adapterBlocked && !sb.sleepDisabled && rtClean.stored?.controlMode == .managed && rtClean.stored?.cyclePhase == .discharging, "ordinary shutdown restores hardware while preserving managed/discharging")

        let d2 = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtClean
        )
        let stStop = try d2.restoreAndStop()
        check(stStop.controlMode == .normal && !stStop.normalCeilingEnabled && !hw.telemetry.adapterBlocked && rtClean.stored?.normalCeilingEnabled == false, "restoreAndStop clears ceiling & restores hardware")
    }

    static func updateConfigImmediateReconcileAndOptimisticConcurrency() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 95, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore(),
            instanceId: "inst-cfg-1"
        )
        hw.telemetry.chargeInhibitAvailable = true
        hw.telemetry.chargeInhibitKey = "CHTE"
        hw.telemetry.batteryPercent = 30
        _ = try ctrl.setMode(.managed)

        let validRev = ctrl.status().stateRev

        // Optimistic concurrency on set_config / updateConfig
        var threwInst = false
        do {
            _ = try ctrl.updateConfig(minBatteryPercent: 25, expectedInstanceId: "wrong-inst", expectedStateRev: validRev)
        } catch ControllerError.instanceMismatch {
            threwInst = true
        }
        check(threwInst, "updateConfig must reject mismatched expectedInstanceId")

        var threwStale = false
        do {
            _ = try ctrl.updateConfig(minBatteryPercent: 25, expectedInstanceId: "inst-cfg-1", expectedStateRev: validRev + 42)
        } catch ControllerError.staleStateRevision {
            threwStale = true
        }
        check(threwStale, "updateConfig must reject stale expectedStateRev")

        // Matching instanceId + stateRev succeeds and immediately reconciles phase
        let st1 = try ctrl.updateConfig(
            minBatteryPercent: 35,
            expectedInstanceId: "inst-cfg-1",
            expectedStateRev: validRev
        )
        check(st1.cyclePhase == .recharging && !hw.telemetry.adapterBlocked && sb.sleepDisabled, "raising min >= batt immediately switches to recharging and restores AC while keeping 24/7 keep-awake")

        hw.telemetry.batteryPercent = 88
        let st2 = try ctrl.updateConfig(maxBatteryPercent: 85)
        check(st2.cyclePhase == .holding && hw.telemetry.chargeInhibited && st2.autoRestoredReason == nil, "lowering max <= batt immediately engages holding")

        hw.telemetry.batteryPercent = 85
        let st3 = try ctrl.updateConfig(maxBatteryPercent: 87)
        check(st3.cyclePhase == .recharging && !hw.telemetry.chargeInhibited, "raising max > batt while holding immediately clears inhibit")
    }

    static func normalModeCeilingAndZeroBlipHandoff() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        var fakeUptime: TimeInterval = 1000.0
        hw.telemetry.chargeInhibitAvailable = false
        hw.telemetry.batteryPercent = 95

        let sg = SleepGuard(backend: sb, snapshotPath: snap)
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: sg,
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 15, maxBatteryPercent: 95, normalMaxBatteryPercent: 95, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore(),
            uptimeProvider: { fakeUptime }
        )
        ctrl.startup()
        check(ctrl.status().controlMode == .normal && ctrl.status().normalCeilingActive && hw.telemetry.adapterBlocked && sb.sleepDisabled, "normal ceiling active with CHIE=0x08 at 95%")

        // Zero-blip handoff normal <-> managed
        let writesBeforeToManaged = hw.writeHistory.count
        let stManaged = try ctrl.setMode(.managed)
        check(stManaged.controlMode == .managed && stManaged.cyclePhase == .discharging && hw.writeHistory.count == writesBeforeToManaged, "normal -> managed zero-blip")

        let writesBeforeToNormal = hw.writeHistory.count
        let stNormal = try ctrl.setMode(.normal)
        check(stNormal.controlMode == .normal && stNormal.normalCeilingActive && hw.writeHistory.count == writesBeforeToNormal, "managed -> normal zero-blip")

        // 60s cooldown holds at 92% within 20s, disengages after 60s
        fakeUptime += 20.0
        hw.telemetry.batteryPercent = 92
        check(ctrl.reconcileTick() == .normalCeilingSailingBlock && hw.telemetry.adapterBlocked, "60s cooldown prevents rapid disengage")
        fakeUptime += 45.0
        check(ctrl.reconcileTick() == .normalCeilingResumedCharge && !hw.telemetry.adapterBlocked && sg.isHeld, "disengages CHIE after 60s cooldown while 24/7 keep-awake remains held")

        // Symmetric forceRecharge & forceDischarge
        hw.telemetry.batteryPercent = 55
        _ = try ctrl.setMode(.managed)
        let stRech = try ctrl.forceRecharge()
        check(stRech.controlMode == .managed && stRech.cyclePhase == .recharging && !hw.telemetry.adapterBlocked, "forceRecharge enters recharging")
        let stDis = try ctrl.forceDischarge()
        check(stDis.controlMode == .managed && stDis.cyclePhase == .discharging && hw.telemetry.adapterBlocked, "forceDischarge re-enters discharging")
    }

    static func cdhashPeerAuthorizerAndLiveSocketAuditToken() throws {
        // 1. Live kernel LOCAL_PEERTOKEN -> SecCode CDHash extraction over real AF_UNIX socketpair
        var pair: [Int32] = [-1, -1]
        check(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, "socketpair succeeded")
        defer {
            Darwin.close(pair[0])
            Darwin.close(pair[1])
        }
        let selfCDHash = PeerCodeSignInspector.copyPeerCDHash(socketFD: pair[0])
        check(selfCDHash != nil && (40...64).contains(selfCDHash!.count), "LOCAL_PEERTOKEN extracted valid hex CDHash (\(selfCDHash ?? "nil"))")

        // 2. Unit-level CDHashPeerAuthorizer matrix + (mtime, ino) reload
        let allowPath = NSTemporaryDirectory() + "md-allow-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: allowPath) }
        let trustedHash = selfCDHash ?? String(repeating: "a", count: 40)
        let otherHash = String(repeating: "b", count: 40)

        let authorizer = CDHashPeerAuthorizer(allowlistPath: allowPath, requireRootOwnedFile: false)
        let rootPeer = PeerIdentity(uid: 0, isRoot: true, isConsoleUser: false, cdhash: nil)
        let trustedConsole = PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: trustedHash)
        let untrustedConsole = PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: otherHash)
        let unsignedConsole = PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: nil)
        let otherUser = PeerIdentity(uid: 502, isRoot: false, isConsoleUser: false, cdhash: trustedHash)

        // Missing allowlist: read-only status/hello still open to console user, mutating denied
        check(authorizer.authorize(peer: trustedConsole, command: "hello") == nil, "console allowed hello without allowlist")
        check(authorizer.authorize(peer: trustedConsole, command: "status") == nil, "console allowed status without allowlist")
        check(authorizer.authorize(peer: otherUser, command: "status")?.errorCode == IPCErrorCode.unauthorizedNonConsoleUser, "non-console denied status")
        check(authorizer.authorize(peer: trustedConsole, command: "set_enabled")?.errorCode == IPCErrorCode.unauthorizedClientAllowlistMissing, "missing allowlist denies mutating command")

        // Write allowlist with otherHash first
        try JSONEncoder().encode(AllowedClientsFile(cdhashes: [otherHash])).write(to: URL(fileURLWithPath: allowPath), options: .atomic)
        check(authorizer.authorize(peer: trustedConsole, command: "toggle")?.errorCode == IPCErrorCode.unauthorizedClientBinary, "unlisted CDHash denied toggle")
        check(authorizer.authorize(peer: unsignedConsole, command: "toggle")?.errorCode == IPCErrorCode.peerIdentityUnverifiable, "missing peer CDHash denied")

        // Atomic replacement of allowlist updates inode/mtime -> reloads automatically and authorizes trustedConsole!
        try JSONEncoder().encode(AllowedClientsFile(cdhashes: [trustedHash.uppercased()])).write(to: URL(fileURLWithPath: allowPath), options: .atomic)
        for cmd in ["set_enabled", "toggle", "set_mode", "set_config", "force_discharge", "force_recharge"] {
            check(authorizer.authorize(peer: trustedConsole, command: cmd) == nil, "trusted CDHash allowed \(cmd)")
            check(authorizer.authorize(peer: untrustedConsole, command: cmd)?.errorCode == IPCErrorCode.unauthorizedClientBinary, "untrusted CDHash denied \(cmd)")
        }

        // Root-only lifecycle commands & default-deny unknown commands
        check(authorizer.authorize(peer: rootPeer, command: "prepare_upgrade") == nil, "root allowed prepare_upgrade")
        check(authorizer.authorize(peer: rootPeer, command: "restore_and_stop") == nil, "root allowed restore_and_stop")
        check(authorizer.authorize(peer: trustedConsole, command: "prepare_upgrade")?.errorCode == IPCErrorCode.unauthorizedRootRequired, "console denied prepare_upgrade")
        check(authorizer.authorize(peer: trustedConsole, command: "restore_and_stop")?.errorCode == IPCErrorCode.unauthorizedRootRequired, "console denied restore_and_stop")
        check(authorizer.authorize(peer: rootPeer, command: "reset_session")?.errorCode == IPCErrorCode.unknownCommand, "unknown command default-denied even for root")
        check(authorizer.authorize(peer: trustedConsole, command: "unknown_cmd")?.errorCode == IPCErrorCode.unknownCommand, "unknown command default-denied for console")

        // Production root-ownership check rejects non-root allowlist when geteuid() != 0
        if geteuid() != 0 {
            let strictAuth = CDHashPeerAuthorizer(allowlistPath: allowPath, requireRootOwnedFile: true)
            check(strictAuth.authorize(peer: trustedConsole, command: "toggle")?.errorCode == IPCErrorCode.unauthorizedClientAllowlistMissing, "strict root-owned check rejects user-owned allowlist")
        }

        // 3. End-to-end IPCServer + IPCClient verification (umask/0660, serverUID check, persistent keep-alive, live CDHash auth)
        let sockPath = "/tmp/md-ipc-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(sockPath) }
        let myUID = geteuid()
        let consoleUIDForTest: uid_t = (myUID >= 500) ? myUID : 501

        let server = IPCServer(
            socketPath: sockPath,
            authorizer: authorizer,
            consoleUIDProvider: { consoleUIDForTest }
        ) { req, _ in
            if req.command == "hello" {
                return IPCResponse(
                    ok: true,
                    message: "pong",
                    handshake: DaemonHandshake(apiVersion: 2, daemonBuildId: "2.0.0", daemonSourceHash: "2.0.0", instanceId: "srv-1", keepAlive: true)
                )
            }
            return IPCResponse(ok: true, message: req.command)
        }
        try server.start()
        defer { server.stop() }

        var sockStat = stat()
        check(stat(sockPath, &sockStat) == 0 && (sockStat.st_mode & 0o777) == 0o660, "IPCServer socket permissions must be 0660")

        // Default IPCClient requires serverUID == 0 -> rejects non-root server socket
        if myUID != 0 {
            let strictClient = IPCClient(socketPath: sockPath)
            var rejectedNonRoot = false
            do {
                _ = try strictClient.send(IPCRequest(command: "status"))
            } catch let err as IPCError {
                rejectedNonRoot = (err.errorCode == IPCErrorCode.untrustedDaemonPeer)
            }
            check(rejectedNonRoot, "default IPCClient must reject non-root server socket via getpeereid")
        }

        if myUID >= 500 || myUID == 0 {
            let kaClient = IPCClient(socketPath: sockPath, keepAlive: true, expectedServerUID: myUID)
            defer { kaClient.close() }
            let hs = try kaClient.hello()
            check(hs.keepAlive == true && hs.instanceId == "srv-1", "persistent client negotiated keep-alive")
            let r1 = try kaClient.send(IPCRequest(command: "status"))
            let r2 = try kaClient.send(IPCRequest(command: "toggle"))
            check(r1.ok && r2.ok && r2.message == "toggle", "persistent socket reused and live CDHash authorized toggle")
        }
    }

    static func thermalCutoffAndHysteresisLockout() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        var currentThermal: ProcessInfo.ThermalState = .nominal

        let rt = InMemoryRuntimeStateStore()
        let sg = SleepGuard(backend: sb, snapshotPath: snap)
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: sg,
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, normalMaxBatteryPercent: 90, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rt,
            thermalStateProvider: { currentThermal }
        )
        ctrl.startup()

        // 1. Active discharging hits 45.0 °C -> emergency restore (CHIE=0x00, SleepGuard released, reason="thermal_safety")
        hw.telemetry.batteryPercent = 70
        hw.telemetry.batteryTempC = 32.0
        _ = try ctrl.setEnabled(true)
        check(hw.telemetry.adapterBlocked && sb.sleepDisabled, "discharging before thermal trip")

        hw.telemetry.batteryTempC = 45.0
        check(ctrl.reconcileTick() == .autoRestoredThermalSafety, "45.0°C triggers thermal safety restore")
        check(!hw.telemetry.adapterBlocked && !sb.sleepDisabled && ctrl.status().cyclePhase == .recharging && ctrl.status().autoRestoredReason == "thermal_safety", "CHIE=0x00 and SleepGuard released on thermal_safety")

        // 2. Hysteresis lockout at 43.0 °C (> 41.0 °C): manual enable, forceDischarge, startup resume, and normal cap-hold ALL blocked!
        hw.telemetry.batteryTempC = 43.0
        var blockedEnableAt43 = false
        do { _ = try ctrl.setEnabled(true) } catch ControllerError.thermalLockout { blockedEnableAt43 = true }
        check(blockedEnableAt43, "manual setEnabled(true) blocked at 43.0°C during thermal hysteresis lockout")

        var blockedForceAt43 = false
        do { _ = try ctrl.forceDischarge() } catch ControllerError.thermalLockout { blockedForceAt43 = true }
        check(blockedForceAt43, "forceDischarge blocked at 43.0°C during thermal hysteresis lockout")

        // Normal-mode cap-hold at 95% (limit 90%) ALSO stays blocked during lockout at 43.0°C
        hw.telemetry.batteryPercent = 95
        _ = try ctrl.setMode(.normal)
        check(!ctrl.status().normalCeilingActive && !hw.telemetry.adapterBlocked, "normal-mode cap-hold must NOT engage during 43.0°C thermal lockout")

        // Startup resume with persisted managed/discharging at 46.0°C fails closed to recharging with thermal_safety
        let rtHotBoot = InMemoryRuntimeStateStore(stored: RuntimeState(controlMode: .managed, cyclePhase: .discharging))
        hw.telemetry.batteryTempC = 46.0
        hw.telemetry.batteryPercent = 70
        let hotBootCtrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtHotBoot,
            thermalStateProvider: { currentThermal }
        )
        hotBootCtrl.startup()
        check(hotBootCtrl.status().cyclePhase == .recharging && hotBootCtrl.status().autoRestoredReason == "thermal_safety" && !hw.telemetry.adapterBlocked, "startup resume enforces thermal lockout")

        // 3. Recovery requires 2 consecutive <= 41.0 °C + nominal/fair readings
        hw.telemetry.batteryTempC = 40.5
        currentThermal = .fair
        // Sample 1 at 40.5°C: still needs 2nd consecutive confirmation
        var blockedFirstCoolSample = false
        do { _ = try ctrl.setEnabled(true) } catch ControllerError.thermalLockout { blockedFirstCoolSample = true }
        check(blockedFirstCoolSample, "first cool sample increments counter without immediately unlocking")

        // Sample 2 at 40.5°C: clears hysteresis lockout and allows re-enable!
        let stResumed = try ctrl.setEnabled(true)
        check(stResumed.controlMode == .managed && stResumed.cyclePhase == .discharging && hw.telemetry.adapterBlocked, "second consecutive <=41.0°C sample clears thermal lockout")

        // 4. Clamshell closed + .serious trips thermal_safety even at 34°C; sensor fault also trips fail-closed
        hw.telemetry.batteryTempC = 34.0
        hw.telemetry.clamshellClosed = true
        currentThermal = .serious
        check(ctrl.reconcileTick() == .autoRestoredThermalSafety && !hw.telemetry.adapterBlocked, "clamshellClosed + .serious triggers thermal_safety")

        hw.telemetry.clamshellClosed = false
        currentThermal = .nominal
        _ = ctrl.reconcileTick() // cool sample 1
        _ = try ctrl.forceDischarge() // cool sample 2 -> discharging
        check(hw.telemetry.adapterBlocked, "discharging resumed")

        hw.telemetry.batteryTempValid = false
        hw.telemetry.batteryTempFault = true
        check(ctrl.reconcileTick() == .autoRestoredThermalSafety && !hw.telemetry.adapterBlocked, "sensor fault triggers fail-closed thermal_safety restore")
    }

    static func nonClobberingSleepGuardCoexistence() throws {
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-sg-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let sg = SleepGuard(backend: sb, snapshotPath: snap, bootUUIDProvider: { "BOOT-1" })

        // 1. Clam Guard already set SleepDisabled = true BEFORE acquire():
        //    weSetIt = false -> zero pmset writes on both acquire() and release()!
        sb.sleepDisabled = true
        try sg.acquire()
        check(sg.isHeld && !sg.ownsSleepDisabled && sb.writeHistory.isEmpty && !FileManager.default.fileExists(atPath: snap), "preexisting external SleepDisabled must NOT write pmset or snapshot")
        check(sg.release() && sb.sleepDisabled == true && sb.writeHistory.isEmpty, "release must leave external SleepDisabled=true untouched")

        // 2. Emergency restore with NO snapshot and external SleepDisabled=true must NEVER blind-write 0!
        check(sg.emergencyRestore() == true && sb.sleepDisabled == true && sb.writeHistory.isEmpty, "emergencyRestore without snapshot must NOT clobber external SleepDisabled")

        // 3. Corrupt snapshot while SleepDisabled=true refuses to blind-write 0
        try Data("corrupt-json".utf8).write(to: URL(fileURLWithPath: snap))
        check(sg.emergencyRestore() == false && sb.sleepDisabled == true && sb.writeHistory.isEmpty, "emergencyRestore with corrupt snapshot and SleepDisabled=true must refuse to clobber")
        try? FileManager.default.removeItem(atPath: snap)

        // 4. Mid-session external clear (`Clam Guard` / user sets SleepDisabled=0 while discharging with lid closed):
        //    Do NOT re-force 1; restore CHIE=0x00 and set autoRestoredReason = "external_sleep_restored"!
        sb.sleepDisabled = false
        sb.writeHistory.removeAll()
        let hw = MockHardware()
        hw.telemetry.clamshellClosed = true
        let sg2 = SleepGuard(backend: sb, snapshotPath: snap, bootUUIDProvider: { "BOOT-1" })
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: sg2,
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        let stOn = try ctrl.setEnabled(true)
        check(stOn.adapterBlocked && stOn.sleepGuardHeldByUs && sb.sleepDisabled == true && sb.writeHistory == [true], "MacDischarge acquired sole SleepGuard ownership")

        // External actor clears SleepDisabled to 0 mid-session
        sb.sleepDisabled = false
        let writesBeforeTick = sb.writeHistory.count
        let outcome = ctrl.reconcileTick()
        check(outcome == .autoRestoredExternalSleep, "external SleepDisabled drop returns autoRestoredExternalSleep")
        check(sb.sleepDisabled == false && sb.writeHistory.count == writesBeforeTick, "must NOT re-force pmset disablesleep 1 after external clear")
        let stAfter = ctrl.status()
        check(!hw.telemetry.adapterBlocked && stAfter.cyclePhase == .recharging && stAfter.autoRestoredReason == "external_sleep_restored" && !stAfter.sleepGuardHeldByUs, "restored CHIE=0x00 and exited clamshell discharge with external_sleep_restored")

        // 5. Valid weSetIt=true crash snapshot IS restored to 0 by emergencyRestore()
        try sg2.acquire()
        check(sb.sleepDisabled == true && FileManager.default.fileExists(atPath: snap), "snapshot created for owned session")
        let crashRecoverySG = SleepGuard(backend: sb, snapshotPath: snap, bootUUIDProvider: { "BOOT-1" })
        check(crashRecoverySG.emergencyRestore() == true && sb.sleepDisabled == false && !FileManager.default.fileExists(atPath: snap), "emergencyRestore restores verified owned snapshot to 0")
    }

    static func nonBlockingStatusCacheAndAdaptivePollSchedule() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-cache-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        var fakeUptime: TimeInterval = 500.0

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore(),
            statusCacheTTL: 1.5,
            uptimeProvider: { fakeUptime }
        )
        ctrl.startup()
        check(ctrl.recommendedPollSchedule() == PollSchedule(intervalSeconds: 30.0, leewaySeconds: 5.0), "idle schedule is 30s / 5s leeway")

        // 10 rapid status() calls within 1.5s TTL perform 0 additional hardware sweeps
        let readsAfterStartup = hw.readCount
        for _ in 0..<10 {
            _ = ctrl.status()
        }
        check(hw.readCount == readsAfterStartup, "cached PowerStatus served within 1.5s TTL with zero hardware sweeps")

        // Invalidation immediately triggers fresh read on next status()
        hw.telemetry.batteryPercent = 68
        ctrl.invalidateStatusCache()
        check(ctrl.status().batteryPercent == 68 && hw.readCount == readsAfterStartup + 1, "invalidateStatusCache refreshes on next status()")

        // Active discharge (> min + 3) -> 5s / 1s leeway; near floor (<= min + 3) -> 2s / 0.3s leeway
        _ = try ctrl.setEnabled(true)
        check(ctrl.recommendedPollSchedule() == PollSchedule(intervalSeconds: 5.0, leewaySeconds: 1.0), "active discharge > min+3 uses 5s / 1s leeway")
        hw.telemetry.batteryPercent = 23
        let beforeTick = hw.readCount
        _ = ctrl.reconcileTick()
        check(ctrl.status().batteryPercent == 23 && hw.readCount == beforeTick + 1, "stable tick shares only its own sensor read")
        hw.onNextRead = {
            hw.telemetry.batteryPercent = 22
            ctrl.invalidateStatusCache()
        }
        _ = ctrl.reconcileTick()
        check(ctrl.status().batteryPercent == 22 && hw.readCount == beforeTick + 3, "power notification during the sweep requires a new read")
        hw.onNextRead = {
            hw.telemetry.batteryPercent = 21
            fakeUptime += 1
        }
        _ = ctrl.reconcileTick()
        check(ctrl.status().batteryPercent == 21 && hw.readCount == beforeTick + 5, "slow tick must not extend the lifetime of old telemetry")
        check(ctrl.recommendedPollSchedule() == PollSchedule(intervalSeconds: 2.0, leewaySeconds: 0.3), "near-floor <= min+3 uses 2s / 0.3s leeway")

        // Non-blocking status() while pmset blocks controller lock on a background thread
        _ = try ctrl.setEnabled(false)
        hw.telemetry.batteryPercent = 60
        sb.setDelaySeconds = 0.25
        let doneSem = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = try? ctrl.setEnabled(true)
            doneSem.signal()
        }
        Thread.sleep(forTimeInterval: 0.04)
        fakeUptime += 10.0 // Force TTL expiration while pmset is mid-flight!
        let t0 = ProcessInfo.processInfo.systemUptime
        let nonBlockingSnap = ctrl.status()
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
        check(nonBlockingSnap.daemonRunning && elapsedMs < 50.0, "status() must return non-blocking (<50ms, actual \(String(format: "%.2f", elapsedMs))ms) while pmset is running")
        _ = doneSem.wait(timeout: .now() + 2.0)
    }

    static func localizedErrorCodesZeroCJKInEnglish() throws {
        let allCodes = [
            IPCErrorCode.daemonUnavailable,
            IPCErrorCode.untrustedDaemonPeer,
            IPCErrorCode.socketError,
            IPCErrorCode.protocolError,
            IPCErrorCode.invalidRequest,
            IPCErrorCode.serverShuttingDown,
            IPCErrorCode.unknownCommand,
            IPCErrorCode.missingParameter,
            IPCErrorCode.peerIdentityUnverifiable,
            IPCErrorCode.unauthorizedRootRequired,
            IPCErrorCode.unauthorizedNonConsoleUser,
            IPCErrorCode.unauthorizedClientBinary,
            IPCErrorCode.unauthorizedClientAllowlistMissing,
            IPCErrorCode.batteryUnknown,
            IPCErrorCode.batteryBelowFloor,
            IPCErrorCode.batteryAtOrAboveCeiling,
            IPCErrorCode.invalidBatteryRange,
            IPCErrorCode.invalidNormalMaxPercent,
            IPCErrorCode.staleStateRevision,
            IPCErrorCode.instanceMismatch,
            IPCErrorCode.lifecycleFrozen,
            IPCErrorCode.pendingRestoreInProgress,
            IPCErrorCode.restoreVerificationFailed,
            IPCErrorCode.thermalLockout,
            IPCErrorCode.smcOpenFailed,
            IPCErrorCode.adapterControlUnsupported,
            IPCErrorCode.chargeInhibitUnsupported,
            IPCErrorCode.privilegeRequired,
            IPCErrorCode.smcReadbackMismatch,
            IPCErrorCode.smcChargeInhibitReadbackMismatch,
            IPCErrorCode.smcWriteFailed,
            IPCErrorCode.sleepGuardFailed,
            IPCErrorCode.sleepGuardTimedOut,
            IPCErrorCode.sleepGuardReadFailed,
            IPCErrorCode.sleepGuardReadbackMismatch,
            IPCErrorCode.sleepGuardCorruptSnapshot,
            IPCErrorCode.upgradeRateLimited,
            IPCErrorCode.upgradeUntrustedURL,
            IPCErrorCode.upgradeNetworkFailed,
            IPCErrorCode.upgradeInvalidRelease,
            IPCErrorCode.upgradeAssetTooLarge,
            IPCErrorCode.upgradeUnsafeArchive,
            IPCErrorCode.upgradeFailed
        ]

        for code in allCodes {
            let en = localizedErrorMessage(code: code, fallback: nil, lang: .en)
            let zh = localizedErrorMessage(code: code, fallback: nil, lang: .zh)
            check(!en.isEmpty && !hasCJK(en), "EN message for \(code) must contain zero CJK: \(en)")
            check(!zh.isEmpty && hasCJK(zh), "ZH message for \(code) must be localized in Chinese: \(zh)")
        }

        // Fallback sanitization guarantees zero CJK leaks in EN even if talking to legacy v1 daemon
        let legacyFallbackEN = localizedErrorMessage(code: nil, fallback: "旧版中文错误信息", lang: "en")
        check(!hasCJK(legacyFallbackEN), "legacy CJK fallback sanitized in EN")
        let openFutureEN = localizedErrorMessage(code: "future_v3_error", fallback: "Future capability unavailable.", lang: "en")
        check(openFutureEN == "Future capability unavailable.", "unknown future open String errorCode uses clean English fallback")
    }

    static func releaseUpdaterSemVerStatusCodesAndAntiDowngrade() throws {
        // Strict SemVer regex `^v([0-9]+)\.([0-9]+)\.([0-9]+)$`
        check(ReleaseVersion.parseTag("v2.1.0") == ReleaseVersion(major: 2, minor: 1, patch: 0), "valid v2.1.0 parses")
        check(ReleaseVersion.parseTag("2.1.0") == nil, "missing v prefix rejected")
        check(ReleaseVersion.parseTag("v2.1.0-beta.1") == nil, "prerelease tag suffix rejected")
        check(ReleaseVersion.parseTag("v2.1") == nil, "2-component version rejected")

        // 1. HTTP 404 -> .noPublishedRelease
        let t404 = MockReleaseTransport()
        t404.fetchHandler = { _, _, _ in (Data(), 404) }
        let res404 = try ReleaseUpdater.checkForUpdate(currentVersionString: "2.0.0", transport: t404)
        check(res404 == .noPublishedRelease(currentVersion: "v2.0.0"), "HTTP 404 returns .noPublishedRelease")

        // 2. HTTP 429 & 403 -> .rateLimited
        for code in [429, 403] {
            let tRate = MockReleaseTransport()
            tRate.fetchHandler = { _, _, _ in (Data(), code) }
            var gotRateLimited = false
            do {
                _ = try ReleaseUpdater.checkForUpdate(currentVersionString: "2.0.0", transport: tRate)
            } catch ReleaseUpdaterError.rateLimited(let sc) where sc == code {
                gotRateLimited = true
            }
            check(gotRateLimited, "HTTP \(code) maps to .rateLimited")
        }

        // 3. Draft / prerelease skipped cleanly as .noPublishedRelease
        let tDraft = MockReleaseTransport()
        tDraft.fetchHandler = { _, _, _ in
            let json = #"{"tag_name":"v2.5.0","draft":true,"prerelease":false,"assets":[]}"#
            return (Data(json.utf8), 200)
        }
        let resDraft = try ReleaseUpdater.checkForUpdate(currentVersionString: "2.0.0", transport: tDraft)
        check(resDraft == .noPublishedRelease(currentVersion: "v2.0.0"), "draft release treated as .noPublishedRelease")

        // 4. Anti-downgrade & same-version guard (v1.9.0 and v2.0.0 -> .upToDate)
        for tag in ["v1.9.0", "v2.0.0"] {
            let tOlder = MockReleaseTransport()
            tOlder.fetchHandler = { _, _, _ in
                let json = """
                {"tag_name":"\(tag)","draft":false,"prerelease":false,"assets":[]}
                """
                return (Data(json.utf8), 200)
            }
            let resOlder = try ReleaseUpdater.checkForUpdate(currentVersionString: "2.0.0", transport: tOlder)
            check(resOlder == .upToDate(currentVersion: "v2.0.0", remoteVersion: tag), "\(tag) <= v2.0.0 must return .upToDate")
        }

        // 5. Newer v2.1.0 with exact release.yml archive asset returns .updateAvailable
        let tNew = MockReleaseTransport()
        tNew.fetchHandler = { _, _, _ in
            let json = """
            {
              "tag_name": "v2.1.0",
              "draft": false,
              "prerelease": false,
              "html_url": "https://github.com/eatingDream/mac-discharge/releases/tag/v2.1.0",
              "assets": [
                {
                  "name": "mac-discharge-v2.1.0-macos-arm64.tar.gz",
                  "browser_download_url": "https://github.com/eatingDream/mac-discharge/releases/download/v2.1.0/mac-discharge-v2.1.0-macos-arm64.tar.gz",
                  "size": 1024000
                }
              ]
            }
            """
            return (Data(json.utf8), 200)
        }
        let res = try ReleaseUpdater.checkForUpdate(currentVersionString: "2.0.0", transport: tNew)
        if case .updateAvailable(let info) = res {
            check(info.tagName == "v2.1.0" && info.archiveName == "mac-discharge-v2.1.0-macos-arm64.tar.gz", "v2.1.0 updateAvailable extracts exact archive asset")
        } else {
            check(false, "expected .updateAvailable for v2.1.0")
        }
    }

    static func releaseUpdaterHostPinningAndRedirect() throws {
        // 1. Direct URL pinning validation
        check((try? ReleaseUpdater.validateRemoteURL(URL(string: "https://api.github.com/repos/eatingDream/mac-discharge/releases/latest")!)) != nil, "api.github.com HTTPS allowed")
        check((try? ReleaseUpdater.validateRemoteURL(URL(string: "https://release-assets.githubusercontent.com/file.tar.gz")!)) != nil, "release-assets.githubusercontent.com HTTPS allowed")

        for bad in [
            "http://github.com/eatingDream/mac-discharge/releases/download/v2.1.0/a.tar.gz",
            "https://evil.example.com/mac-discharge-v2.1.0-macos-arm64.tar.gz",
            "https://github.com.evil.example/file.tar.gz",
            "https://user@github.com/file.tar.gz"
        ] {
            var rejected = false
            do {
                try ReleaseUpdater.validateRemoteURL(URL(string: bad)!)
            } catch ReleaseUpdaterError.untrustedRemoteURL {
                rejected = true
            }
            check(rejected, "untrusted URL must be rejected: \(bad)")
        }

        // 2. PinnedRedirectSessionDelegate blocks redirect to untrusted host while allowing GitHub CDN
        let delegate = PinnedRedirectSessionDelegate()
        let dummySession = URLSession(configuration: .ephemeral)
        defer { dummySession.invalidateAndCancel() }
        let dummyTask = dummySession.dataTask(with: ReleaseConstants.latestReleaseURL)
        let dummyResp = HTTPURLResponse(url: ReleaseConstants.latestReleaseURL, statusCode: 302, httpVersion: nil, headerFields: nil)!

        var allowedReq: URLRequest? = URLRequest(url: URL(string: "https://github.com/placeholder")!)
        delegate.urlSession(
            dummySession,
            task: dummyTask,
            willPerformHTTPRedirection: dummyResp,
            newRequest: URLRequest(url: URL(string: "https://objects.githubusercontent.com/asset.tar.gz")!)
        ) { req in allowedReq = req }
        check(allowedReq != nil && delegate.rejectedRedirectURL == nil, "trusted CDN redirect allowed")

        var blockedReq: URLRequest? = URLRequest(url: ReleaseConstants.latestReleaseURL)
        let evilURL = URL(string: "https://attacker.invalid/malicious.tar.gz")!
        delegate.urlSession(
            dummySession,
            task: dummyTask,
            willPerformHTTPRedirection: dummyResp,
            newRequest: URLRequest(url: evilURL)
        ) { req in blockedReq = req }
        check(blockedReq == nil && delegate.rejectedRedirectURL == evilURL, "untrusted redirect target blocked and recorded")

        // 3. Untrusted asset download URL inside release payload rejected
        let tBadAsset = MockReleaseTransport()
        tBadAsset.fetchHandler = { _, _, _ in
            let json = """
            {
              "tag_name": "v2.1.0",
              "draft": false,
              "prerelease": false,
              "assets": [
                {"name": "mac-discharge-v2.1.0-macos-arm64.tar.gz", "browser_download_url": "https://evil.example.com/x.tar.gz"}
              ]
            }
            """
            return (Data(json.utf8), 200)
        }
        var rejectedAssetURL = false
        do {
            _ = try ReleaseUpdater.checkForUpdate(currentVersionString: "2.0.0", transport: tBadAsset)
        } catch ReleaseUpdaterError.untrustedRemoteURL {
            rejectedAssetURL = true
        }
        check(rejectedAssetURL, "untrusted asset browser_download_url rejected")
    }

    static func releaseUpdaterTarSafetyValidation() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("md-tar-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        func runTar(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            p.arguments = args
            try p.run()
            p.waitUntilExit()
            check(p.terminationStatus == 0, "tar \(args.joined(separator: " ")) should succeed")
        }

        // 1. Valid release.yml-layout tarball passes
        let validStage = workDir.appendingPathComponent("valid-stage", isDirectory: true)
        try fm.createDirectory(at: validStage.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try fm.createDirectory(at: validStage.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: validStage.appendingPathComponent("MacDischarge.app/Contents/MacOS"), withIntermediateDirectories: true)
        try Data("#!/bin/bash\n".utf8).write(to: validStage.appendingPathComponent("scripts/install.sh"))
        try Data("cli".utf8).write(to: validStage.appendingPathComponent("bin/mac-discharge"))
        try Data("daemon".utf8).write(to: validStage.appendingPathComponent("bin/mac-discharge-daemon"))
        try Data("app".utf8).write(to: validStage.appendingPathComponent("MacDischarge.app/Contents/MacOS/MacDischarge"))

        let validTar = workDir.appendingPathComponent("valid.tar.gz")
        try runTar(["-czf", validTar.path, "-C", validStage.path, "."])
        try ReleaseUpdater.validateArchiveSafety(at: validTar)

        // 2. Symlink tarball rejected
        let symStage = workDir.appendingPathComponent("sym-stage", isDirectory: true)
        try fm.copyItem(at: validStage, to: symStage)
        try fm.createSymbolicLink(atPath: symStage.appendingPathComponent("evil-link").path, withDestinationPath: "/etc/passwd")
        let symTar = workDir.appendingPathComponent("symlink.tar.gz")
        try runTar(["-czf", symTar.path, "-C", symStage.path, "."])
        var rejectedSymlink = false
        do {
            try ReleaseUpdater.validateArchiveSafety(at: symTar)
        } catch ReleaseUpdaterError.unsafeArchive {
            rejectedSymlink = true
        }
        check(rejectedSymlink, "tarball containing symlink must be rejected")

        // 3. Tar-slip (`../`) tarball crafted via Python tarfile rejected
        let slipTar = workDir.appendingPathComponent("tarslip.tar.gz")
        let py = Process()
        py.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        py.arguments = [
            "-c",
            """
            import io, tarfile, sys
            with tarfile.open(sys.argv[1], "w:gz") as tf:
                for name in ["./scripts/install.sh", "./bin/mac-discharge", "./bin/mac-discharge-daemon", "./MacDischarge.app/Contents/MacOS/MacDischarge", "../../etc/cron.d/pwn"]:
                    info = tarfile.TarInfo(name)
                    data = b"x"
                    info.size = len(data)
                    tf.addfile(info, io.BytesIO(data))
            """,
            slipTar.path
        ]
        try py.run()
        py.waitUntilExit()
        check(py.terminationStatus == 0, "python3 test tar-slip fixture created")
        var rejectedSlip = false
        do {
            try ReleaseUpdater.validateArchiveSafety(at: slipTar)
        } catch ReleaseUpdaterError.unsafeArchive {
            rejectedSlip = true
        }
        check(rejectedSlip, "tarball containing ../ traversal must be rejected")

        // 4. Uncompressed extraction-bomb (>150 MiB logical entry size inside tiny gzip) rejected before extraction
        let bombTar = workDir.appendingPathComponent("tarbomb.tar.gz")
        let pyBomb = Process()
        pyBomb.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        pyBomb.arguments = [
            "-c",
            """
            import io, tarfile, sys
            class ZeroReader:
                def __init__(self, n): self.rem = n
                def read(self, sz=-1):
                    if self.rem <= 0: return b""
                    k = self.rem if sz < 0 else min(sz, self.rem)
                    self.rem -= k
                    return b"\\x00" * k
            with tarfile.open(sys.argv[1], "w:gz", compresslevel=1) as tf:
                for name in ["./scripts/install.sh", "./bin/mac-discharge", "./bin/mac-discharge-daemon", "./MacDischarge.app/Contents/MacOS/MacDischarge"]:
                    info = tarfile.TarInfo(name)
                    info.size = 1
                    tf.addfile(info, io.BytesIO(b"x"))
                bomb = tarfile.TarInfo("./MacDischarge.app/Contents/Resources/huge.bin")
                bomb.size = 160 * 1024 * 1024
                tf.addfile(bomb, ZeroReader(bomb.size))
            """,
            bombTar.path
        ]
        try pyBomb.run()
        pyBomb.waitUntilExit()
        check(pyBomb.terminationStatus == 0, "python3 test tar-bomb fixture created")
        var rejectedBomb = false
        do {
            try ReleaseUpdater.validateArchiveSafety(at: bombTar)
        } catch ReleaseUpdaterError.unsafeArchive(let detail) {
            rejectedBomb = detail.contains("exceed")
        }
        check(rejectedBomb, "tarball exceeding 150 MiB uncompressed limit must be rejected by size budget check")
    }

    static func fourModeHierarchyPhysicalFlowAndCycleTransitions() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let rtStore = InMemoryRuntimeStateStore()
        let cfg = InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 95, normalMaxBatteryPercent: 95, clamshellKeepAwake: false))

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtStore,
            thermalStateProvider: { .nominal }
        )
        hw.telemetry.batteryPercent = 50
        hw.telemetry.chargeInhibitAvailable = false
        ctrl.startup()

        // 1. Fresh install with normalMax < 100 -> Charge Limit (.normalCeiling), charging on AC -> green flow
        let stLimit = ctrl.status()
        check(stLimit.displayControlMode == .normalCeiling && !stLimit.controlOff, "default startup enters normalCeiling")
        check(stLimit.physicalPowerFlow == .chargingOrHoldingAC, "charging on AC is green flow")

        // 2. Full 100% -> .full (controlOff == false, normalCeilingEnabled == false)
        let stFull = try ctrl.setMode(.normal, overrideNormalCeilingEnabled: false)
        check(stFull.displayControlMode == .full && !stFull.controlOff && !stFull.normalCeilingEnabled, "full-charge enters .full without controlOff")
        check(stFull.physicalPowerFlow == .chargingOrHoldingAC, "full-charge on AC is green flow")

        // 3. Off -> .off (controlOff == true) and persisted across restart
        let stOff = try ctrl.setEnabled(false)
        check(stOff.displayControlMode == .off && stOff.controlOff && !stOff.normalCeilingEnabled, "off sets controlOff=true and .off")
        let ctrlRestart = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtStore,
            thermalStateProvider: { .nominal }
        )
        ctrlRestart.startup()
        check(ctrlRestart.status().displayControlMode == .off && ctrlRestart.status().controlOff, "controlOff persists across daemon restart")

        // 4. Managed Range Cycle -> .managed + hit_floor & hit_ceiling transitions + physical power flow
        let stDis = try ctrlRestart.setMode(.managed)
        check(stDis.displayControlMode == .managed && !stDis.controlOff && stDis.cyclePhase == .discharging, "managed discharging enters .managed")
        check(stDis.physicalPowerFlow == .dischargingOrBlocked && stDis.cycleTransition == nil, "discharging is red flow with nil cycleTransition")

        // Hit 20% floor -> recharging + cycleTransition == "hit_floor" + green flow
        hw.telemetry.batteryPercent = 20
        check(ctrlRestart.reconcileTick() == .autoRestoredLowBattery(percent: 20), "hits 20% floor")
        let stFloor = ctrlRestart.status()
        check(stFloor.displayControlMode == .managed && stFloor.cyclePhase == .recharging, "remains in managed recharging leg")
        check(stFloor.cycleTransition == "hit_floor" && stFloor.autoRestoredReason == "low_battery_floor", "records hit_floor transition")
        check(stFloor.physicalPowerFlow == .chargingOrHoldingAC, "recharging on AC is green flow")

        // Hit 95% ceiling -> discharging + cycleTransition == "hit_ceiling" + red flow
        hw.telemetry.batteryPercent = 95
        check(ctrlRestart.reconcileTick() == .cycledToDischarge(percent: 95), "hits 95% ceiling and cycles to discharge")
        let stCeiling = ctrlRestart.status()
        check(stCeiling.displayControlMode == .managed && stCeiling.cyclePhase == .discharging, "cycles to managed discharging leg")
        check(stCeiling.cycleTransition == "hit_ceiling" && stCeiling.autoRestoredReason == nil, "records hit_ceiling and clears autoRestoredReason")
        check(stCeiling.physicalPowerFlow == .dischargingOrBlocked, "discharging from ceiling is red flow")
    }

    static func alwaysOnClamshellKeepAwakeLifecycle() throws {
        let hw = MockHardware()
        hw.telemetry.physicallyPluggedIn = false
        hw.telemetry.externalConnected = false
        hw.telemetry.rawExternalConnected = false
        hw.telemetry.acPresentFlag = false
        hw.telemetry.isCharging = false
        hw.telemetry.batteryPercent = 64
        hw.telemetry.batteryTempC = 31.5

        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-247-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let currentThermal: ProcessInfo.ThermalState = .nominal
        let sg = SleepGuard(backend: sb, snapshotPath: snap, bootUUIDProvider: { "BOOT-247" })
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: sg,
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 10, maxBatteryPercent: 80, normalMaxBatteryPercent: 95, clamshellKeepAwake: false)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore(),
            thermalStateProvider: { currentThermal }
        )
        ctrl.startup()
        check(!ctrl.status().sleepDisabledActive && !ctrl.status().sleepGuardHeldByUs, "starts off when toggle is false")

        // 1. Turning clamshellKeepAwake ON while unplugged immediately engages SleepDisabled=1
        let stOn = try ctrl.updateConfig(clamshellKeepAwake: true)
        check(
            stOn.clamshellKeepAwake
                && stOn.sleepDisabledActive
                && stOn.sleepGuardHeldByUs
                && stOn.clamshellSleepDisplayState == .activeManaged
                && sb.sleepDisabled == true,
            "unplugged battery toggle ON immediately activates 24/7 keep-awake"
        )

        // 2. Stays active across managed/discharging unplugged, off (controlOff), and normal modes
        _ = try ctrl.setMode(.managed)
        _ = ctrl.reconcileTick()
        check(ctrl.status().sleepDisabledActive && ctrl.status().sleepGuardHeldByUs, "stays active unplugged in managed mode")
        _ = try ctrl.setEnabled(false)
        check(ctrl.status().controlOff && ctrl.status().sleepDisabledActive && ctrl.status().sleepGuardHeldByUs, "stays active when power control is off")

        // 3. Thermal emergency (>= 45°C) while unplugged releases SleepDisabled fail-closed; 2 cool samples re-arm it
        hw.telemetry.batteryTempC = 45.5
        check(ctrl.reconcileTick() == .autoRestoredThermalSafety, "thermal cutoff fires even when unplugged while holding 24/7 keep-awake")
        check(!sb.sleepDisabled && !sg.isHeld && ctrl.status().clamshellSleepDisplayState == .standbyManaged, "thermal cutoff releases SleepDisabled and shows standbyManaged")

        hw.telemetry.batteryTempC = 39.0
        _ = ctrl.reconcileTick() // cool sample 1
        check(!sb.sleepDisabled, "still in thermal hysteresis after 1 cool sample")
        _ = ctrl.reconcileTick() // cool sample 2 -> clears lockout & re-acquires!
        check(sb.sleepDisabled && sg.ownsSleepDisabled, "24/7 keep-awake re-engages automatically after thermal cool-down")

        // 4. Mid-session external clear pauses without re-forcing pmset; explicit set_config(true) re-arms it
        sb.sleepDisabled = false
        let writesBeforeExternal = sb.writeHistory.count
        check(ctrl.reconcileTick() == .autoRestoredExternalSleep, "external clear detected while unplugged")
        check(!sb.sleepDisabled && sb.writeHistory.count == writesBeforeExternal, "must NOT re-force pmset after external clear")
        _ = ctrl.reconcileTick()
        check(!sb.sleepDisabled && sb.writeHistory.count == writesBeforeExternal, "subsequent tick also stays paused without re-forcing pmset")

        let stRearmed = try ctrl.updateConfig(clamshellKeepAwake: true)
        check(stRearmed.sleepDisabledActive && stRearmed.sleepGuardHeldByUs && sb.sleepDisabled, "explicit clamshellKeepAwake=true re-arms after external clear")

        // 5. Hot-upgrade handoff while unplugged preserves SleepDisabled=1 without blip
        _ = try ctrl.prepareForUpgrade(ttlSeconds: 30)
        ctrl.shutdown()
        check(sb.sleepDisabled == true, "hot-upgrade handoff preserves 24/7 SleepDisabled across restart")

        // 6. Toggle OFF releases immediately; ordinary shutdown / restoreAndStop also always release
        let sg2 = SleepGuard(backend: sb, snapshotPath: snap, bootUUIDProvider: { "BOOT-247" })
        let ctrl2 = DischargeController(
            hardware: hw,
            sleepGuard: sg2,
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 10, maxBatteryPercent: 80, normalMaxBatteryPercent: 95, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore(),
            thermalStateProvider: { currentThermal }
        )
        ctrl2.startup()
        check(ctrl2.status().sleepDisabledActive && ctrl2.status().sleepGuardHeldByUs, "new daemon reclaims owned 24/7 SleepDisabled cleanly")
        let stOff = try ctrl2.updateConfig(clamshellKeepAwake: false)
        check(!stOff.sleepDisabledActive && !stOff.sleepGuardHeldByUs && !sb.sleepDisabled, "toggle OFF immediately releases SleepDisabled")
        _ = try ctrl2.updateConfig(clamshellKeepAwake: true)
        check(sb.sleepDisabled == true, "re-enabled before restoreAndStop")
        _ = try ctrl2.restoreAndStop()
        check(sb.sleepDisabled == false && !sg2.isHeld, "restoreAndStop always releases owned SleepDisabled")

        // 7. Delayed powerd propagation wait + strict snapshot cleanup on unverified write
        var fakeNow: TimeInterval = 100.0
        var reads = 0
        var sleepCount = 0
        let propagated = LiveSleepSettingBackend.waitForPropagation(
            expected: true,
            timeout: 2.0,
            pollInterval: 0.025,
            uptime: { fakeNow },
            sleep: { dt in
                sleepCount += 1
                fakeNow += dt
            },
            read: {
                reads += 1
                return reads >= 3
            }
        )
        check(propagated == true && reads == 3 && sleepCount == 2, "waitForPropagation polls until powerd commits SleepDisabled")

        var timeoutReads = 0
        let timedOut = LiveSleepSettingBackend.waitForPropagation(
            expected: true,
            timeout: 0.06,
            pollInterval: 0.025,
            uptime: { fakeNow },
            sleep: { dt in fakeNow += dt },
            read: {
                timeoutReads += 1
                return false
            }
        )
        check(timedOut == false && timeoutReads >= 3, "waitForPropagation stops cleanly after timeout on persistent mismatch")

        // If SleepDisabled is still false even after settle wait, remove the unverified snapshot
        // so a later external sleep manager is never misattributed as owned by MacDischarge.
        let lagBackend = MockSleepBackend()
        let lagSnap = NSTemporaryDirectory() + "md-lag-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: lagSnap) }
        let lagSG = SleepGuard(backend: lagBackend, snapshotPath: lagSnap, bootUUIDProvider: { "BOOT-LAG" })
        lagBackend.ignoreNextSet = true
        var sawMismatch = false
        do {
            try lagSG.acquire()
        } catch SleepGuardError.readbackMismatch(expected: true, actual: false) {
            sawMismatch = true
        }
        check(sawMismatch && !FileManager.default.fileExists(atPath: lagSnap), "readbackMismatch with SleepDisabled=false cleans up unverified snapshot")
        lagBackend.sleepDisabled = true // simulate external manager enabling SleepDisabled later
        try lagSG.acquire()
        check(lagSG.isHeld && !lagSG.ownsSleepDisabled, "subsequent external SleepDisabled is NOT misattributed as self-owned")
        lagBackend.sleepDisabled = false
        _ = lagSG.release()

        // Actual pmset execution failure while SleepDisabled stays false still cleans up snapshot
        lagBackend.failNextSet = true
        var sawPmsetFail = false
        do {
            try lagSG.acquire()
        } catch SleepGuardError.pmsetFailed {
            sawPmsetFail = true
        }
        check(sawPmsetFail && !FileManager.default.fileExists(atPath: lagSnap), "pmsetFailed cleans up unused snapshot")

        // 8. External-clear pause survives daemon restart and does NOT re-force SleepDisabled=1
        let rtExt = InMemoryRuntimeStateStore()
        let sbExt = MockSleepBackend()
        let snapExt = NSTemporaryDirectory() + "md-ext-restart-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snapExt) }
        let hwExt = MockHardware()
        hwExt.telemetry.physicallyPluggedIn = false
        hwExt.telemetry.externalConnected = false
        hwExt.telemetry.rawExternalConnected = false
        hwExt.telemetry.batteryPercent = 70
        let ctrlExt1 = DischargeController(
            hardware: hwExt,
            sleepGuard: SleepGuard(backend: sbExt, snapshotPath: snapExt, bootUUIDProvider: { "BOOT-EXT" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 10, maxBatteryPercent: 80, normalMaxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtExt
        )
        ctrlExt1.startup()
        check(sbExt.sleepDisabled == true, "initial 24/7 keep-awake acquired before external clear")
        sbExt.sleepDisabled = false
        let writesBeforeExtRestart = sbExt.writeHistory.count
        check(ctrlExt1.reconcileTick() == .autoRestoredExternalSleep, "external clear detected in normal mode")
        let ctrlExt2 = DischargeController(
            hardware: hwExt,
            sleepGuard: SleepGuard(backend: sbExt, snapshotPath: snapExt, bootUUIDProvider: { "BOOT-EXT" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 10, maxBatteryPercent: 80, normalMaxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtExt
        )
        ctrlExt2.startup()
        _ = ctrlExt2.reconcileTick()
        check(sbExt.sleepDisabled == false && sbExt.writeHistory.count == writesBeforeExtRestart, "external-clear pause survives daemon restart without re-forcing pmset")
        _ = try ctrlExt2.updateConfig(clamshellKeepAwake: true)
        check(sbExt.sleepDisabled == true && ctrlExt2.status().autoRestoredReason == nil, "explicit re-enable clears external_sleep_restored and re-acquires")

        // 9. Interrupted restoreAndStop persists pendingRestoreReleaseSleepGuard across restart
        let rtStop = InMemoryRuntimeStateStore()
        let sbStop = MockSleepBackend()
        let snapStop = NSTemporaryDirectory() + "md-stop-restart-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snapStop) }
        let hwStop = MockHardware()
        hwStop.telemetry.batteryPercent = 65
        let ctrlStop1 = DischargeController(
            hardware: hwStop,
            sleepGuard: SleepGuard(backend: sbStop, snapshotPath: snapStop, bootUUIDProvider: { "BOOT-STOP" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 10, maxBatteryPercent: 80, normalMaxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtStop
        )
        ctrlStop1.startup()
        check(sbStop.sleepDisabled == true, "keep-awake held before interrupted restoreAndStop")
        sbStop.failNextSet = true
        var stopThrew = false
        do {
            _ = try ctrlStop1.restoreAndStop()
        } catch {
            stopThrew = true
        }
        check(stopThrew && sbStop.sleepDisabled == true, "restoreAndStop fails closed and keeps pendingRestore when SleepGuard release fails")
        let ctrlStop2 = DischargeController(
            hardware: hwStop,
            sleepGuard: SleepGuard(backend: sbStop, snapshotPath: snapStop, bootUUIDProvider: { "BOOT-STOP" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 10, maxBatteryPercent: 80, normalMaxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtStop
        )
        ctrlStop2.startup()
        check(sbStop.sleepDisabled == false && !ctrlStop2.status().pendingRestore, "restarted daemon honors persisted pendingRestoreReleaseSleepGuard")
        check(rtStop.stored?.pendingRestore == false && rtStop.stored?.pendingRestoreReleaseSleepGuard == false, "pendingRestoreReleaseSleepGuard cleared after completion")

        // 10. Toggle clamshellKeepAwake OFF while AC is actively blocked immediately releases SleepGuard
        let hwBlk = MockHardware()
        hwBlk.telemetry.batteryPercent = 65
        let sbBlk = MockSleepBackend()
        let snapBlk = NSTemporaryDirectory() + "md-blk-off-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snapBlk) }
        let ctrlBlk = DischargeController(
            hardware: hwBlk,
            sleepGuard: SleepGuard(backend: sbBlk, snapshotPath: snapBlk, bootUUIDProvider: { "BOOT-BLK" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 80, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        _ = try ctrlBlk.setEnabled(true)
        check(hwBlk.telemetry.adapterBlocked && sbBlk.sleepDisabled == true, "discharging holds both AC block and SleepGuard")
        let stToggleOffWhileBlocked = try ctrlBlk.updateConfig(clamshellKeepAwake: false)
        check(hwBlk.telemetry.adapterBlocked && !stToggleOffWhileBlocked.sleepDisabledActive && !sbBlk.sleepDisabled, "toggling clamshellKeepAwake OFF while AC blocked immediately releases SleepGuard")

        // 11. Persistent SleepGuard failure does NOT block passthrough charge-limit control
        let hwLim = MockHardware()
        hwLim.telemetry.chargeInhibitAvailable = true
        hwLim.telemetry.batteryPercent = 85
        let sbLim = MockSleepBackend()
        let snapLim = NSTemporaryDirectory() + "md-lim-fail-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snapLim) }
        try Data("corrupt-snapshot".utf8).write(to: URL(fileURLWithPath: snapLim))
        let ctrlLim = DischargeController(
            hardware: hwLim,
            sleepGuard: SleepGuard(backend: sbLim, snapshotPath: snapLim, bootUUIDProvider: { "BOOT-LIM" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 80, normalMaxBatteryPercent: 80, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        ctrlLim.startup()
        let outLim = ctrlLim.reconcileTick()
        check(hwLim.telemetry.chargeInhibited && outLim == .normalCeilingHoldingPassthrough, "persistent SleepGuard error must NOT block normal passthrough charge ceiling")

        // 12. Thermal hazard during pendingRestore retry releases SleepGuard once AC is confirmed even if chargeInhibit restore fails
        let hwPen = MockHardware()
        hwPen.telemetry.chargeInhibitAvailable = true
        hwPen.telemetry.batteryPercent = 78
        let sbPen = MockSleepBackend()
        let snapPen = NSTemporaryDirectory() + "md-pen-therm-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snapPen) }
        let ctrlPen = DischargeController(
            hardware: hwPen,
            sleepGuard: SleepGuard(backend: sbPen, snapshotPath: snapPen, bootUUIDProvider: { "BOOT-PEN" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 80, normalMaxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        ctrlPen.startup()
        hwPen.telemetry.chargeInhibited = true
        check(sbPen.sleepDisabled == true, "keep-awake active before pendingRestore")
        hwPen.failNextInhibitClear = true
        _ = try? ctrlPen.forceRecharge()
        check(ctrlPen.status().pendingRestore && sbPen.sleepDisabled == true, "pendingRestore active with keep-awake retained before thermal hazard")
        hwPen.telemetry.batteryTempC = 46.0
        hwPen.failNextInhibitClear = true
        _ = ctrlPen.reconcileTick()
        check(ctrlPen.status().pendingRestore && sbPen.sleepDisabled == false, "thermal hazard during pendingRestore retry releases SleepGuard after AC confirmation even if chargeInhibit restore keeps failing")
    }

    static func liveHardwareReadOnlyProbeIfEnabled() throws {
        guard ProcessInfo.processInfo.environment["MAC_DISCHARGE_LIVE_HW"] == "1" else {
            return
        }
        let hw = try LiveSMCHardwareBackend()
        let t1 = hw.readTelemetry()
        let t2 = hw.readTelemetry() // Exercises keyInfo cache, probed candidate mask, cached IOKit services, and cached USB-PD SOP
        check(t1.smcAvailable && t2.smcAvailable, "AppleSMC should be available")
        check(t1.adapterControlAvailable && !t1.adapterKey.isEmpty, "adapter control key should be detected")
        check((0...100).contains(t1.batteryPercent), "battery percent valid (\(t1.batteryPercent))")
        check(t1.batteryTempValid && !t1.batteryTempFault, "live AppleSmartBatteryPack temperature must be valid")
        if let tempC = t1.batteryTempC {
            check(tempC >= 10.0 && tempC <= 85.0, "live battery temperature in [10, 85] °C (\(tempC) °C)")
        }
        if let design = t1.designCapacityMAh {
            check(design > 0, "designCapacityMAh must be positive when present")
        }
        check(!hasCJK(t1.adapterProtocol), "adapterProtocol must be pure ASCII (\(t1.adapterProtocol))")
        check(hw.currentBootUUID() != nil, "kern.bootsessionuuid must be readable")
    }

    static func batteryHealthCalculationAndCodableBackwardsCompat() throws {
        let health = PowerStatus.computeBatteryHealth(
            designCapacityMAh: 6075,
            nominalCapacityMAh: 5362,
            rawMaxCapacityMAh: 5212
        )
        check(health.systemHealthPercent == 88, "systemHealthPercent rounds 5362/6075 to 88%")
        check(health.rawHealthPercent == 85.8, "rawHealthPercent rounds 5212/6075 to 85.8%")

        let missingDesign = PowerStatus.computeBatteryHealth(
            designCapacityMAh: nil,
            nominalCapacityMAh: 5362,
            rawMaxCapacityMAh: 5212
        )
        check(missingDesign.systemHealthPercent == nil && missingDesign.rawHealthPercent == nil, "missing design capacity yields nil health")

        let telem = PowerTelemetry(
            batteryPercent: 80,
            designCapacityMAh: 6075,
            nominalCapacityMAh: 5362,
            rawMaxCapacityMAh: 5212,
            cycleCount: 340
        )
        let status = PowerStatus(
            daemonRunning: true,
            telemetry: telem,
            config: AppConfig(),
            sleepDisabledActive: false,
            sleepGuardHeldByUs: false
        )
        check(status.systemHealthPercent == 88, "PowerStatus populates systemHealthPercent")
        check(status.rawHealthPercent == 85.8, "PowerStatus populates rawHealthPercent")
        check(status.cycleCount == 340, "PowerStatus populates cycleCount")

        let encoded = try JSONEncoder().encode(status)
        let decoded = try JSONDecoder().decode(PowerStatus.self, from: encoded)
        check(decoded.designCapacityMAh == 6075, "round-trip designCapacityMAh")
        check(decoded.nominalCapacityMAh == 5362, "round-trip nominalCapacityMAh")
        check(decoded.rawMaxCapacityMAh == 5212, "round-trip rawMaxCapacityMAh")
        check(decoded.cycleCount == 340, "round-trip cycleCount")
        check(decoded.systemHealthPercent == 88, "round-trip systemHealthPercent")
        check(decoded.rawHealthPercent == 85.8, "round-trip rawHealthPercent")

        let legacyJSON = """
        {"daemonRunning":true,"batteryPercent":75,"externalConnected":true,"isCharging":false}
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(PowerStatus.self, from: legacyJSON)
        check(legacyDecoded.systemHealthPercent == nil && legacyDecoded.rawHealthPercent == nil, "legacy JSON decodes cleanly with nil health")
    }

    static func crossModeStepperConfigAndForceRechargeFromHolding() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let rtStore = InMemoryRuntimeStateStore()
        let cfg = InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 80, normalMaxBatteryPercent: 95, clamshellKeepAwake: false))

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtStore,
            thermalStateProvider: { .nominal }
        )
        hw.telemetry.batteryPercent = 70
        hw.telemetry.chargeInhibitAvailable = true
        ctrl.startup()

        // 1. In normal mode, updating managed [min, max] preserves normal mode and persists bounds.
        let stNorm = try ctrl.updateConfig(minBatteryPercent: 25, maxBatteryPercent: 85)
        check(stNorm.controlMode == .normal && stNorm.minBatteryPercent == 25 && stNorm.maxBatteryPercent == 85, "updating range bounds in normal mode preserves normal mode")

        // 2. Switch to managed, update normalMaxBatteryPercent -> preserves managed mode.
        _ = try ctrl.setMode(.managed)
        let stMan = try ctrl.updateConfig(normalMaxBatteryPercent: 90)
        check(stMan.controlMode == .managed && stMan.normalMaxBatteryPercent == 90, "updating normalMax in managed mode preserves managed mode")

        // 3. Enter recharging, reach holding at 85%, then drop to 83% and call forceRecharge -> transitions to recharging.
        _ = try ctrl.forceRecharge()
        hw.telemetry.batteryPercent = 85
        _ = ctrl.reconcileTick()
        check(ctrl.status().cyclePhase == .holding, "reaches holding at ceiling")
        hw.telemetry.batteryPercent = 83
        let stRec = try ctrl.forceRecharge()
        check(stRec.controlMode == .managed && stRec.cyclePhase == .recharging, "forceRecharge from holding enters recharging")

        // 4. Unplugged in managed recharging preserves isPhysicallyPluggedInHint == false.
        hw.telemetry.externalConnected = false
        hw.telemetry.rawExternalConnected = false
        hw.telemetry.acPresentFlag = false
        hw.telemetry.physicallyPluggedIn = false
        hw.telemetry.acPort = -1
        hw.telemetry.isCharging = false
        ctrl.invalidateStatusCache()
        let stUnplugged = ctrl.status()
        check(!stUnplugged.isPhysicallyPluggedInHint && stUnplugged.cyclePhase == .recharging, "unplugged recharging keeps physicallyPluggedInHint false")

        // 5. All 5 ClamshellSleepDisplayState & localized badge/detail combinations (EN zero-CJK + ZH).
        var sample = stUnplugged
        let cases: [(Bool, Bool, Bool, ClamshellSleepDisplayState, String, String)] = [
            (true, true, true, .activeManaged, "Active · Managed", "已生效 · 本机托管"),
            (true, false, true, .activeExternalManagedOn, "Active · External", "已生效 · 外部常驻"),
            (true, false, false, .activeExternalUnmanaged, "Active · External", "已生效 · 外部开启"),
            (false, false, true, .standbyManaged, "Standby · Managed", "待命 · 本机托管"),
            (false, false, false, .offUnmanaged, "Off · Unmanaged", "未开启 · 未托管"),
        ]
        for (active, held, keepAwake, expected, expEn, expZh) in cases {
            sample.sleepDisabledActive = active
            sample.sleepGuardHeldByUs = held
            sample.clamshellKeepAwake = keepAwake
            check(sample.clamshellSleepDisplayState == expected, "clamshellSleepDisplayState \(expected)")
            check(sample.localizedClamshellBadge(lang: .en) == expEn, "EN badge \(expEn)")
            check(sample.localizedClamshellBadge(lang: .zh) == expZh, "ZH badge \(expZh)")
            let enDetail = sample.localizedClamshellDetail(lang: .en)
            let zhDetail = sample.localizedClamshellDetail(lang: .zh)
            check(!enDetail.isEmpty && enDetail.unicodeScalars.allSatisfy { $0.value < 0x4E00 || $0.value > 0x9FFF }, "EN detail has zero CJK")
            check(!zhDetail.isEmpty, "ZH detail non-empty")
        }
    }

    static func manualCycleTransitionsAndEffectiveChargingSync() throws {
        let hw = MockHardware()
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-t-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let rtStore = InMemoryRuntimeStateStore()
        let cfg = InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 95, normalMaxBatteryPercent: 95, clamshellKeepAwake: false))

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: cfg,
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtStore,
            thermalStateProvider: { .nominal }
        )
        ctrl.startup()
        _ = try ctrl.setMode(.managed)

        // 1. Hit 20% floor -> cycleTransition == "hit_floor", autoRestoredReason == "low_battery_floor".
        hw.telemetry.batteryPercent = 20
        check(ctrl.reconcileTick() == .autoRestoredLowBattery(percent: 20), "hits floor at 20%")
        check(ctrl.status().cycleTransition == "hit_floor", "records hit_floor before manual override")

        // 2. Manual forceRecharge at 58% must clear stale hit_floor / hit_ceiling so UI never reports floor hit at 58%.
        hw.telemetry.batteryPercent = 58
        let stManualRech = try ctrl.forceRecharge()
        check(stManualRech.controlMode == .managed && stManualRech.cyclePhase == .recharging, "forceRecharge at 58% enters recharging")
        check(stManualRech.cycleTransition == "manual_recharge", "forceRecharge replaces hit_floor with manual_recharge")
        check(stManualRech.autoRestoredReason == nil, "forceRecharge clears autoRestoredReason")

        // 3. Hit 95% ceiling -> cycleTransition == "hit_ceiling", then manual forceDischarge at 58% clears hit_ceiling.
        hw.telemetry.batteryPercent = 95
        check(ctrl.reconcileTick() == .cycledToDischarge(percent: 95), "hits ceiling at 95%")
        check(ctrl.status().cycleTransition == "hit_ceiling", "records hit_ceiling")
        hw.telemetry.batteryPercent = 58
        let stManualRechFromCeiling = try ctrl.forceRecharge()
        check(stManualRechFromCeiling.cycleTransition == "manual_recharge", "forceRecharge clears hit_ceiling")
        let stManualDis = try ctrl.forceDischarge()
        check(stManualDis.cycleTransition == "manual_discharge", "forceDischarge sets manual_discharge")

        // 4. Effective charging detection reconciles lagging AppleSmartBattery.IsCharging against live watts & control state.
        let chargingTelem = PowerTelemetry(
            adapterBlocked: false,
            chargeInhibited: false,
            batteryPercent: 58,
            externalConnected: true,
            rawExternalConnected: true,
            acPresentFlag: true,
            physicallyPluggedIn: true,
            acPort: 1,
            isCharging: false, // simulates 10-20s IORegistry IsCharging lag while charging at +65.4W
            batteryWatts: 65.4,
            adapterWatts: 78.0,
            systemLoadWatts: 12.6
        )
        let stLaggingCharge = PowerStatus(
            daemonRunning: true,
            controlMode: .managed,
            cyclePhase: .recharging,
            telemetry: chargingTelem,
            config: AppConfig(),
            sleepDisabledActive: false,
            sleepGuardHeldByUs: false
        )
        check(stLaggingCharge.isEffectivelyCharging, "batteryWatts > 0.5 while unblocked & plugged marks isEffectivelyCharging true despite IsCharging lag")

        let blockedTelem = PowerTelemetry(
            adapterBlocked: true,
            chargeInhibited: false,
            batteryPercent: 58,
            externalConnected: true,
            rawExternalConnected: true,
            acPresentFlag: true,
            physicallyPluggedIn: true,
            acPort: 1,
            isCharging: true, // simulates lagging IsCharging=true right after Discharge Now
            batteryWatts: -12.4,
            adapterWatts: 0.0,
            systemLoadWatts: 12.4
        )
        let stLaggingDischarge = PowerStatus(
            daemonRunning: true,
            controlMode: .managed,
            cyclePhase: .discharging,
            blockRequested: true,
            telemetry: blockedTelem,
            config: AppConfig(),
            sleepDisabledActive: false,
            sleepGuardHeldByUs: false
        )
        check(!stLaggingDischarge.isEffectivelyCharging, "adapterBlocked or negative batteryWatts marks isEffectivelyCharging false despite IsCharging lag")
    }

    static func fileStoresRoundTripPermissionsAndSymlinkRejection() throws {
        let rootDir = FileManager.default.temporaryDirectory.appendingPathComponent("md-filestores-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let storeDir = rootDir.appendingPathComponent("nested-support")
        let cfgPath = storeDir.appendingPathComponent("config.json").path
        let rtPath = storeDir.appendingPathComponent("runtime_state.json").path
        let victimPath = rootDir.appendingPathComponent("victim.json").path

        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let victimOriginal = #"{"minBatteryPercent":75,"maxBatteryPercent":95,"normalMaxBatteryPercent":100,"clamshellKeepAwake":true}"#.data(using: .utf8)!
        try victimOriginal.write(to: URL(fileURLWithPath: victimPath))
        chmod(victimPath, 0o644)

        let cfgStore = FileConfigStore(path: cfgPath)
        check(cfgStore.load() == AppConfig(), "missing config returns default AppConfig")

        let expectedCfg = AppConfig(minBatteryPercent: 25, maxBatteryPercent: 80, normalMaxBatteryPercent: 90, clamshellKeepAwake: true)
        try cfgStore.save(expectedCfg)
        check(cfgStore.load() == expectedCfg, "FileConfigStore round-trips saved AppConfig")

        var cfgStat = stat()
        check(lstat(cfgPath, &cfgStat) == 0, "config.json exists on disk")
        check((cfgStat.st_mode & 0o777) == 0o600, "config.json enforces 0600 permissions (got \(String(cfgStat.st_mode & 0o777, radix: 8)))")

        // Overwriting a world-readable 0644 config.json restores strict 0600 permissions
        chmod(cfgPath, 0o644)
        let updatedCfg = AppConfig(minBatteryPercent: 30, maxBatteryPercent: 85, normalMaxBatteryPercent: 95, clamshellKeepAwake: false)
        try cfgStore.save(updatedCfg)
        check(lstat(cfgPath, &cfgStat) == 0 && (cfgStat.st_mode & 0o777) == 0o600, "re-saving config.json resets permissions to 0600")
        check(cfgStore.load() == updatedCfg, "FileConfigStore round-trips updated AppConfig")

        // FileRuntimeStateStore round-trip, 0600 permissions, corrupt detection, and clear
        let rtStore = FileRuntimeStateStore(path: rtPath)
        check(rtStore.load() == .missing, "missing runtime_state.json returns .missing")

        let expectedRt = RuntimeState(
            controlMode: .managed,
            cyclePhase: .recharging,
            pendingRestore: false,
            normalCeilingEnabled: true,
            controlOff: false,
            cycleTransition: "hit_floor",
            autoRestoredReason: "low_battery_floor",
            autoRestoredAtPercent: 30,
            autoRestoredAtISO: "2026-11-30T12:00:00Z",
            updatedAtISO: "2026-11-30T12:00:05Z"
        )
        try rtStore.save(expectedRt)
        var rtStat = stat()
        check(lstat(rtPath, &rtStat) == 0, "runtime_state.json exists on disk")
        check((rtStat.st_mode & 0o777) == 0o600, "runtime_state.json enforces 0600 permissions (got \(String(rtStat.st_mode & 0o777, radix: 8)))")
        check(rtStore.load() == .loaded(expectedRt), "FileRuntimeStateStore round-trips RuntimeState")

        chmod(rtPath, 0o644)
        try rtStore.save(expectedRt)
        check(lstat(rtPath, &rtStat) == 0 && (rtStat.st_mode & 0o777) == 0o600, "re-saving runtime_state.json resets permissions to 0600")

        let leftoverTemps = (try? FileManager.default.contentsOfDirectory(atPath: storeDir.path))?.filter { $0.contains(".tmp.") } ?? []
        check(leftoverTemps.isEmpty, "atomic writes leave zero temporary files")

        try "{corrupt".data(using: .utf8)!.write(to: URL(fileURLWithPath: rtPath))
        check(rtStore.load() == .corrupt, "corrupt runtime_state.json returns .corrupt")
        rtStore.clear()
        check(rtStore.load() == .missing, "clear removes runtime_state.json")

        // Symlink target rejection for FileConfigStore & FileRuntimeStateStore (zero victim mutation)
        _ = unlink(cfgPath)
        check(symlink(victimPath, cfgPath) == 0, "created config symlink")
        check(cfgStore.load() == AppConfig(), "FileConfigStore.load rejects symlink target and falls back to default AppConfig")
        var cfgSymRejected = false
        do {
            try cfgStore.save(expectedCfg)
        } catch let err as NSError {
            cfgSymRejected = (err.domain == NSPOSIXErrorDomain && err.code == Int(ELOOP))
        }
        check(cfgSymRejected, "FileConfigStore.save rejects symlink target with ELOOP")
        _ = unlink(cfgPath)

        check(symlink(victimPath, rtPath) == 0, "created runtime_state symlink")
        check(rtStore.load() == .corrupt, "FileRuntimeStateStore.load rejects symlink target as .corrupt")
        var rtSymRejected = false
        do {
            try rtStore.save(expectedRt)
        } catch let err as NSError {
            rtSymRejected = (err.domain == NSPOSIXErrorDomain && err.code == Int(ELOOP))
        }
        check(rtSymRejected, "FileRuntimeStateStore.save rejects symlink target with ELOOP")
        _ = unlink(rtPath)

        // Symlinked parent directory rejection
        let symDirPath = rootDir.appendingPathComponent("sym-dir").path
        check(symlink(storeDir.path, symDirPath) == 0, "created symlink parent directory")
        let symDirStore = FileConfigStore(path: symDirPath + "/config.json")
        var dirSymRejected = false
        do {
            try symDirStore.save(expectedCfg)
        } catch let err as NSError {
            dirSymRejected = (err.domain == NSPOSIXErrorDomain && err.code == Int(ELOOP))
        }
        check(dirSymRejected, "FileConfigStore.save rejects symlinked parent directory with ELOOP")

        var victimStat = stat()
        check(lstat(victimPath, &victimStat) == 0 && (victimStat.st_mode & 0o777) == 0o644, "symlink target permissions remain untouched")
        let victimAfter = try Data(contentsOf: URL(fileURLWithPath: victimPath))
        check(victimAfter == victimOriginal, "symlink target contents remain untouched")
    }

    static func applyUpgradeAuthorizationWireAndFallbackDetection() throws {
        // 1. PeerCodeSignInspector & CDHashPeerAuthorizer matrix for "apply_upgrade"
        check(PeerCodeSignInspector.isMutatingCommand("apply_upgrade"), "apply_upgrade must be classified as a mutating command")
        check(!PeerCodeSignInspector.isMutatingCommand("status"), "status must remain read-only")

        let allowPath = NSTemporaryDirectory() + "md-allow-upg-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: allowPath) }
        let trustedHash = String(repeating: "c", count: 40)
        let unlistedHash = String(repeating: "d", count: 40)

        let authorizer = CDHashPeerAuthorizer(allowlistPath: allowPath, requireRootOwnedFile: false)
        let rootPeer = PeerIdentity(uid: 0, isRoot: true, isConsoleUser: false, cdhash: nil)
        let trustedConsole = PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: trustedHash)
        let unlistedConsole = PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: unlistedHash)
        let unsignedConsole = PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: nil)
        let nonConsoleUser = PeerIdentity(uid: 502, isRoot: false, isConsoleUser: false, cdhash: trustedHash)

        // Missing allowlist rejects console user while allowing root
        check(authorizer.authorize(peer: rootPeer, command: "apply_upgrade") == nil, "root peer allowed apply_upgrade")
        check(
            authorizer.authorize(peer: trustedConsole, command: "apply_upgrade")?.errorCode == IPCErrorCode.unauthorizedClientAllowlistMissing,
            "missing allowlist rejects apply_upgrade"
        )
        check(
            authorizer.authorize(peer: nonConsoleUser, command: "apply_upgrade")?.errorCode == IPCErrorCode.unauthorizedNonConsoleUser,
            "non-console user denied apply_upgrade even with matching CDHash"
        )
        check(
            authorizer.authorize(peer: unsignedConsole, command: "apply_upgrade")?.errorCode == IPCErrorCode.peerIdentityUnverifiable,
            "unsigned peer without CDHash denied apply_upgrade"
        )

        try JSONEncoder().encode(AllowedClientsFile(cdhashes: [trustedHash])).write(
            to: URL(fileURLWithPath: allowPath),
            options: .atomic
        )
        check(authorizer.authorize(peer: trustedConsole, command: "apply_upgrade") == nil, "console peer with listed CDHash allowed apply_upgrade")
        check(
            authorizer.authorize(peer: unlistedConsole, command: "apply_upgrade")?.errorCode == IPCErrorCode.unauthorizedClientBinary,
            "console peer with unlisted CDHash denied apply_upgrade"
        )
        check(
            authorizer.authorize(peer: rootPeer, command: "apply_upgrade_custom_url")?.errorCode == IPCErrorCode.unknownCommand,
            "unknown command rejected even for root"
        )

        // 2. Wire serialization: zero URL/path fields in IPCRequest; attacker-injected keys ignored
        let injectedJSON = #"{"command":"apply_upgrade","noLaunch":true,"archiveURL":"https://evil.invalid/a.tar.gz","tarPath":"/tmp/pwn.tar.gz"}"#
        let decodedReq = try JSONDecoder().decode(IPCRequest.self, from: Data(injectedJSON.utf8))
        check(decodedReq.command == "apply_upgrade" && decodedReq.noLaunch == true, "apply_upgrade decodes command and noLaunch")
        let reencodedObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(decodedReq)) as? [String: Any]
        check(
            reencodedObj?["archiveURL"] == nil && reencodedObj?["tarPath"] == nil,
            "IPCRequest wire schema strips/excludes any client archiveURL or tarPath fields"
        )

        // Timeout constants
        check(IPCClient.defaultTimeoutSeconds == 5, "normal IPCClient default timeout stays 5s")
        check(IPCClient.upgradeTimeoutSeconds == 180, "apply_upgrade IPCClient timeout is 180s")
        check(
            ReleaseUpdater.ipcErrorCode(for: .assetTooLarge(name: "x.tar.gz", sizeBytes: 60_000_000, maxBytes: 50_000_000))
                == IPCErrorCode.upgradeAssetTooLarge,
            "assetTooLarge maps to dedicated upgrade_asset_too_large errorCode"
        )

        // IPCResponse upgrade metadata round-trip
        let upgResp = IPCResponse(
            ok: true,
            message: "upgraded",
            currentVersion: "v2.3.0",
            remoteVersion: "v2.4.0",
            upgradedVersion: "v2.4.0"
        )
        let decodedResp = try JSONDecoder().decode(IPCResponse.self, from: JSONEncoder().encode(upgResp))
        check(
            decodedResp.ok && decodedResp.currentVersion == "v2.3.0" && decodedResp.upgradedVersion == "v2.4.0",
            "IPCResponse preserves currentVersion and upgradedVersion"
        )

        // 3. CLI / MenuBarApp legacy fallback predicate
        check(
            ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(
                response: IPCResponse(ok: false, errorCode: IPCErrorCode.unknownCommand, error: "Unsupported command: apply_upgrade")
            ),
            "pre-v2.4.0 unknown_command triggers privileged fallback"
        )
        check(
            ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(
                response: IPCResponse(ok: false, apiVersion: nil, errorCode: nil, error: "Unsupported command")
            ),
            "legacy v1 unsupported command error triggers privileged fallback"
        )
        check(
            ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(error: IPCError.daemonUnavailable),
            "offline daemon socket triggers privileged fallback"
        )
        for nonFallbackResp in [
            IPCResponse(ok: true, upgradedVersion: "v2.4.0"),
            IPCResponse(ok: false, errorCode: IPCErrorCode.unauthorizedClientBinary, error: "bad hash"),
            IPCResponse(ok: false, errorCode: IPCErrorCode.unauthorizedNonConsoleUser, error: "non-console"),
            IPCResponse(ok: false, errorCode: IPCErrorCode.upgradeUnsafeArchive, error: "bad archive"),
            IPCResponse(ok: false, errorCode: IPCErrorCode.upgradeUntrustedURL, error: "bad host")
        ] {
            check(
                !ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(response: nonFallbackResp),
                "must NOT fall back on response \(nonFallbackResp.errorCode ?? "ok")"
            )
        }
        check(
            !ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(
                error: IPCError.socketError("Untrusted server peer uid=501 (expected uid=0)")
            ),
            "must NOT fall back when daemon socket peer UID is untrusted"
        )
    }

    static func daemonSelfUpdaterAtomicSwapSecurityAndConcurrency() throws {
        let fm = FileManager.default
        let resolvedTmpBase: String = {
            guard let cReal = realpath(fm.temporaryDirectory.path, nil) else {
                return fm.temporaryDirectory.path
            }
            defer { free(cReal) }
            return String(cString: cReal)
        }()
        let sandbox = URL(fileURLWithPath: resolvedTmpBase, isDirectory: true)
            .appendingPathComponent("md-selfupg-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }

        let supportDir = sandbox.appendingPathComponent("support", isDirectory: true)
        let libexecDir = sandbox.appendingPathComponent("libexec", isDirectory: true)
        let fakeHome = sandbox.appendingPathComponent("home-user", isDirectory: true)
        let fixturesDir = sandbox.appendingPathComponent("fixtures", isDirectory: true)
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: libexecDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try fm.createDirectory(at: fixturesDir, withIntermediateDirectories: true)

        func runCmd(_ exe: String, _ args: [String], input: Data? = nil) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            if let input = input {
                let pipe = Pipe()
                p.standardInput = pipe
                try p.run()
                pipe.fileHandleForWriting.write(input)
                pipe.fileHandleForWriting.closeFile()
            } else {
                try p.run()
            }
            p.waitUntilExit()
            check(p.terminationStatus == 0, "\(exe) \(args.joined(separator: " ")) must succeed")
        }

        // Helper to compile a tiny arm64 Mach-O with a unique marker constant so each binary gets a distinct SHA-256 CDHash.
        func buildSignedMachO(at outURL: URL, tagMarker: String, sign: Bool = true) throws {
            let src = """
            static const char kMarker[] = "\(tagMarker)";
            int main(void) { return kMarker[0] == 0 ? 1 : 0; }
            """
            try runCmd(
                "/usr/bin/clang",
                ["-arch", "arm64", "-mmacosx-version-min=13.0", "-x", "c", "-", "-o", outURL.path],
                input: Data(src.utf8)
            )
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outURL.path)
            if sign {
                try runCmd("/usr/bin/codesign", ["--force", "--sign", "-", outURL.path])
            } else {
                // Strip linker-generated ad-hoc signature so codesign --verify --strict fails.
                _ = try? runCmd("/usr/bin/codesign", ["--remove-signature", outURL.path])
            }
        }

        func buildReleaseTarball(name: String, markerPrefix: String, signDaemon: Bool = true) throws -> (tarURL: URL, appHash: String?, cliHash: String?) {
            let pkgRoot = fixturesDir.appendingPathComponent("pkg-\(name)", isDirectory: true)
            let appMacOS = pkgRoot.appendingPathComponent("MacDischarge.app/Contents/MacOS", isDirectory: true)
            let binDir = pkgRoot.appendingPathComponent("bin", isDirectory: true)
            let scriptsDir = pkgRoot.appendingPathComponent("scripts", isDirectory: true)
            try fm.createDirectory(at: appMacOS, withIntermediateDirectories: true)
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: scriptsDir, withIntermediateDirectories: true)

            let infoPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleExecutable</key>
                <string>MacDischarge</string>
                <key>CFBundleIdentifier</key>
                <string>com.macdischarge.menubar</string>
                <key>CFBundleName</key>
                <string>MacDischarge</string>
                <key>CFBundlePackageType</key>
                <string>APPL</string>
                <key>CFBundleShortVersionString</key>
                <string>\(markerPrefix)</string>
                <key>CFBundleVersion</key>
                <string>\(markerPrefix)</string>
            </dict>
            </plist>
            """
            try Data(infoPlist.utf8).write(to: pkgRoot.appendingPathComponent("MacDischarge.app/Contents/Info.plist"))
            try Data("#!/bin/bash\nexit 0\n".utf8).write(to: scriptsDir.appendingPathComponent("install.sh"))

            let appBin = appMacOS.appendingPathComponent("MacDischarge")
            let cliBin = binDir.appendingPathComponent("mac-discharge")
            let daemonBin = binDir.appendingPathComponent("mac-discharge-daemon")

            try buildSignedMachO(at: appBin, tagMarker: "\(markerPrefix)-app")
            try buildSignedMachO(at: cliBin, tagMarker: "\(markerPrefix)-cli")
            try buildSignedMachO(at: daemonBin, tagMarker: "\(markerPrefix)-daemon", sign: signDaemon)
            try runCmd("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", pkgRoot.appendingPathComponent("MacDischarge.app").path])

            let appH = try? DaemonSelfUpdater.extractVerifiedSHA256CDHash(binaryPath: appBin.path)
            let cliH = try? DaemonSelfUpdater.extractVerifiedSHA256CDHash(binaryPath: cliBin.path)

            let tarURL = fixturesDir.appendingPathComponent("\(name).tar.gz")
            var env = ProcessInfo.processInfo.environment
            env["COPYFILE_DISABLE"] = "1"
            let tarProc = Process()
            tarProc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tarProc.environment = env
            tarProc.arguments = ["-czf", tarURL.path, "-C", pkgRoot.path, "."]
            try tarProc.run()
            tarProc.waitUntilExit()
            check(tarProc.terminationStatus == 0, "packaged fixture tarball \(name)")
            return (tarURL, appH, cliH)
        }

        // Seed initial v2.4.0 live files on disk so we can verify failed upgrades leave them untouched.
        let installedDaemonURL = libexecDir.appendingPathComponent("mac-discharge-daemon")
        let allowlistURL = supportDir.appendingPathComponent("allowed_clients.json")
        let userAppsDir = fakeHome.appendingPathComponent("Applications", isDirectory: true)
        let userBinDir = fakeHome.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: userAppsDir.appendingPathComponent("MacDischarge.app/Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: userBinDir, withIntermediateDirectories: true)
        try buildSignedMachO(at: userAppsDir.appendingPathComponent("MacDischarge.app/Contents/MacOS/MacDischarge"), tagMarker: "v2.4.0-initial-app")
        try buildSignedMachO(at: userBinDir.appendingPathComponent("mac-discharge"), tagMarker: "v2.4.0-initial-cli")
        try buildSignedMachO(at: installedDaemonURL, tagMarker: "v2.4.0-initial-daemon")
        let initialAppHash = try DaemonSelfUpdater.extractVerifiedSHA256CDHash(
            binaryPath: userAppsDir.appendingPathComponent("MacDischarge.app/Contents/MacOS/MacDischarge").path
        )
        try Data("{\"cdhashes\":[\"\(initialAppHash)\"]}\n".utf8).write(to: allowlistURL)

        let myUID = geteuid()
        let myGID = getegid()
        let fakeConsoleUser = ConsoleUserTarget(uid: myUID, gid: myGID, username: "testuser", homeDirectory: fakeHome.path)

        let hw = MockHardware()
        let sb = MockSleepBackend()
        let sleepSnap = supportDir.appendingPathComponent("sleep_snapshot.json").path
        let handoffStore = InMemoryHandoffStore()
        let rtStore = InMemoryRuntimeStateStore()
        let cfgStore = InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, clamshellKeepAwake: true))
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: sleepSnap),
            configStore: cfgStore,
            handoffStore: handoffStore,
            runtimeStateStore: rtStore,
            thermalStateProvider: { .nominal }
        )
        ctrl.startup()
        _ = try ctrl.setEnabled(true)
        check(hw.telemetry.adapterBlocked && sb.sleepDisabled, "active clamshell discharge started prior to upgrade")

        let unsignedFixture = try buildReleaseTarball(name: "unsigned-v2.5.0", markerPrefix: "2.5.0-unsigned", signDaemon: false)
        let validFixture = try buildReleaseTarball(name: "valid-v2.5.0", markerPrefix: "2.5.0-signed", signDaemon: true)

        func makeReleaseJSON(tag: String, downloadURL: String? = nil) -> Data {
            let dl = downloadURL ?? "https://github.com/eatingDream/mac-discharge/releases/download/\(tag)/mac-discharge-\(tag)-macos-arm64.tar.gz"
            return Data("""
            {
              "tag_name": "\(tag)",
              "draft": false,
              "prerelease": false,
              "html_url": "https://github.com/eatingDream/mac-discharge/releases/tag/\(tag)",
              "assets": [
                {
                  "name": "mac-discharge-\(tag)-macos-arm64.tar.gz",
                  "browser_download_url": "\(dl)",
                  "size": 65536
                }
              ]
            }
            """.utf8)
        }

        let countLock = NSLock()
        var downloadCount = 0
        var restartCount = 0
        var lastRestartNoLaunch: Bool?
        var activeMockTransport = MockReleaseTransport()

        let makeEnv: () -> DaemonUpgradeEnvironment = {
            DaemonUpgradeEnvironment(
                supportDir: supportDir.path,
                allowedClientsPath: allowlistURL.path,
                installedDaemonPath: installedDaemonURL.path,
                rootHierarchyCheckPaths: [
                    (supportDir.path, true),
                    (libexecDir.path, true)
                ],
                requireRootOwnership: false,
                currentVersionProvider: { "2.4.0" },
                transportFactory: { activeMockTransport },
                consoleUserResolver: { fakeConsoleUser },
                stopMenuBarAppHandler: { _ in },
                prepareUpgradeHandoff: { ttl in try ctrl.prepareForUpgrade(ttlSeconds: ttl) },
                cancelUpgradeHandoff: { ctrl.cancelUpgradeHandoff() },
                schedulePostUpgradeRestart: { _, _, noLaunch in
                    countLock.lock()
                    restartCount += 1
                    lastRestartNoLaunch = noLaunch
                    countLock.unlock()
                }
            )
        }

        // 1. Anti-downgrade & same-version -> .upToDate with 0 downloads and 0 restarts
        for sameOrOlder in ["v2.3.0", "v2.4.0"] {
            let t = MockReleaseTransport()
            t.fetchHandler = { _, _, _ in (makeReleaseJSON(tag: sameOrOlder), 200) }
            activeMockTransport = t
            let updater = DaemonSelfUpdater(environment: makeEnv())
            let res = try updater.applyUpgrade(noLaunch: false)
            check(res == .upToDate(currentVersion: "v2.4.0", remoteVersion: sameOrOlder), "\(sameOrOlder) returns .upToDate")
            check(restartCount == 0, "no restart scheduled on .upToDate")
        }

        // 2. Unsigned daemon binary inside archive rejected BEFORE touching live files; staging cleaned up
        let tUnsigned = MockReleaseTransport()
        tUnsigned.fetchHandler = { _, _, _ in (makeReleaseJSON(tag: "v2.5.0"), 200) }
        tUnsigned.downloadHandler = { _, dst, _ in
            try fm.copyItem(at: unsignedFixture.tarURL, to: dst)
            return 200
        }
        activeMockTransport = tUnsigned
        let badSigUpdater = DaemonSelfUpdater(environment: makeEnv())
        var rejectedBadSig = false
        do {
            _ = try badSigUpdater.applyUpgrade(noLaunch: false)
        } catch ReleaseUpdaterError.unsafeArchive {
            rejectedBadSig = true
        }
        check(rejectedBadSig, "unsigned daemon binary inside release archive must be rejected before swap")
        let allowAfterReject = try JSONDecoder().decode(AllowedClientsFile.self, from: Data(contentsOf: allowlistURL))
        check(allowAfterReject.cdhashes == [initialAppHash] && restartCount == 0, "live allowlist and daemon untouched on signature failure")
        let supportEntriesAfterReject = try fm.contentsOfDirectory(atPath: supportDir.path)
        check(!supportEntriesAfterReject.contains(where: { $0.hasPrefix(".upgrade.") }), "staging directory cleaned up after rejection")

        // 3. Symlink planted at destination target (e.g. ~/.local/bin/mac-discharge -> canary) rejected without clobbering canary
        let canaryFile = sandbox.appendingPathComponent("canary.txt")
        try Data("SAFE".utf8).write(to: canaryFile)
        let savedCLIBackup = sandbox.appendingPathComponent("cli-backup")
        try fm.moveItem(at: userBinDir.appendingPathComponent("mac-discharge"), to: savedCLIBackup)
        try fm.createSymbolicLink(atPath: userBinDir.appendingPathComponent("mac-discharge").path, withDestinationPath: canaryFile.path)

        let tValid = MockReleaseTransport()
        tValid.fetchHandler = { _, _, _ in (makeReleaseJSON(tag: "v2.5.0"), 200) }
        tValid.downloadHandler = { _, dst, _ in
            countLock.lock()
            downloadCount += 1
            countLock.unlock()
            Thread.sleep(forTimeInterval: 0.06)
            try fm.copyItem(at: validFixture.tarURL, to: dst)
            return 200
        }
        activeMockTransport = tValid
        let symUpdater = DaemonSelfUpdater(environment: makeEnv())
        var rejectedDestSymlink = false
        do {
            _ = try symUpdater.applyUpgrade(noLaunch: false)
        } catch ReleaseUpdaterError.upgradeFailed {
            rejectedDestSymlink = true
        }
        check(rejectedDestSymlink, "symlink at ~/.local/bin/mac-discharge must be rejected")
        let canaryContents = try String(contentsOf: canaryFile, encoding: .utf8)
        check(canaryContents == "SAFE", "canary file pointed to by symlink was NOT modified")

        // Restore real binary at ~/.local/bin/mac-discharge
        try fm.removeItem(at: userBinDir.appendingPathComponent("mac-discharge"))
        try fm.moveItem(at: savedCLIBackup, to: userBinDir.appendingPathComponent("mac-discharge"))
        downloadCount = 0

        // 4. Full concurrent applyUpgrade (4 simultaneous threads) -> serialized, downloads & installs ONCE, preserves active discharge handoff!
        let liveUpdater = DaemonSelfUpdater(environment: makeEnv())
        let group = DispatchGroup()
        let resultsLock = NSLock()
        var outcomes: [Result<DaemonUpgradeOutcome, Error>] = []
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                let r = Result { try liveUpdater.applyUpgrade(noLaunch: true) }
                resultsLock.lock()
                outcomes.append(r)
                resultsLock.unlock()
                group.leave()
            }
        }
        let finishedInTime = (group.wait(timeout: .now() + 15.0) == .success)
        if !finishedInTime {
            group.wait()
        }
        check(finishedInTime, "concurrent applyUpgrade calls completed")
        resultsLock.lock()
        let collectedOutcomes = outcomes
        resultsLock.unlock()
        check(collectedOutcomes.count == 4, "all 4 concurrent callers returned")
        for r in collectedOutcomes {
            switch r {
            case .success(.upgraded(let cur, let rel)):
                check(cur == "v2.4.0" && rel.tagName == "v2.5.0", "concurrent caller received upgraded v2.5.0 metadata")
            default:
                check(false, "expected all concurrent callers to succeed with .upgraded")
            }
        }
        check(downloadCount == 1 && restartCount == 1 && lastRestartNoLaunch == true, "concurrent upgrades downloaded once and scheduled restart once")

        // Verify installed code signatures, POSIX modes, CDHash allowlist update, and zero leftover .upgrade.* dirs
        try DaemonSelfUpdater.verifyCodeSignature(path: userAppsDir.appendingPathComponent("MacDischarge.app").path, deep: true)
        try DaemonSelfUpdater.verifyCodeSignature(path: userBinDir.appendingPathComponent("mac-discharge").path, deep: false)
        try DaemonSelfUpdater.verifyCodeSignature(path: installedDaemonURL.path, deep: false)

        let installedAppHash = try DaemonSelfUpdater.extractVerifiedSHA256CDHash(
            binaryPath: userAppsDir.appendingPathComponent("MacDischarge.app/Contents/MacOS/MacDischarge").path
        )
        let installedCLIHash = try DaemonSelfUpdater.extractVerifiedSHA256CDHash(
            binaryPath: userBinDir.appendingPathComponent("mac-discharge").path
        )
        check(installedAppHash == validFixture.appHash && installedCLIHash == validFixture.cliHash, "installed binaries match staged SHA-256 CDHashes")

        let authorizerAfter = CDHashPeerAuthorizer(allowlistPath: allowlistURL.path, requireRootOwnedFile: false)
        check(
            authorizerAfter.authorize(
                peer: PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: installedAppHash),
                command: "apply_upgrade"
            ) == nil,
            "newly installed MacDischarge.app CDHash is immediately authorized"
        )
        check(
            authorizerAfter.authorize(
                peer: PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: installedCLIHash),
                command: "toggle"
            ) == nil,
            "newly installed mac-discharge CLI CDHash is immediately authorized"
        )
        check(
            authorizerAfter.authorize(
                peer: PeerIdentity(uid: 501, isRoot: false, isConsoleUser: true, cdhash: initialAppHash),
                command: "toggle"
            )?.errorCode == IPCErrorCode.unauthorizedClientBinary,
            "replaced v2.4.0 CDHash is revoked from allowlist"
        )

        let finalSupportEntries = try fm.contentsOfDirectory(atPath: supportDir.path)
        check(!finalSupportEntries.contains(where: { $0.hasPrefix(".upgrade.") }), "zero leftover .upgrade.* dirs after successful upgrade")

        // Verify seamless state handoff across daemon shutdown -> launchd KeepAlive respawn
        let writesBeforeShutdown = hw.writeHistory.count
        ctrl.shutdown()
        check(
            hw.telemetry.adapterBlocked && sb.sleepDisabled && hw.writeHistory.count == writesBeforeShutdown,
            "prepareForUpgrade handoff keeps AC blocked and SleepGuard held across daemon exit"
        )

        let respawnedCtrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: sleepSnap),
            configStore: cfgStore,
            handoffStore: handoffStore,
            runtimeStateStore: rtStore,
            thermalStateProvider: { .nominal }
        )
        respawnedCtrl.startup()
        let stRespawned = respawnedCtrl.status()
        check(
            stRespawned.controlMode == .managed && stRespawned.cyclePhase == .discharging && hw.telemetry.adapterBlocked,
            "respawned v2.5.0 daemon seamlessly resumes active managed discharge without power blip"
        )
    }

    private static func makeInteractiveSmokeDaemonServer(
        controller: DischargeController,
        socketPath: String,
        allowlistPath: String
    ) throws -> IPCServer {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            throw NSError(domain: "WatchdogTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "socketpair failed"])
        }
        defer {
            Darwin.close(pair[0])
            Darwin.close(pair[1])
        }
        guard let selfCDHash = PeerCodeSignInspector.copyPeerCDHash(socketFD: pair[0]),
              (40...64).contains(selfCDHash.count) else {
            throw NSError(domain: "WatchdogTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "failed to extract live peer CDHash"])
        }
        try JSONEncoder().encode(AllowedClientsFile(cdhashes: [selfCDHash])).write(
            to: URL(fileURLWithPath: allowlistPath),
            options: .atomic
        )

        let authorizer = CDHashPeerAuthorizer(allowlistPath: allowlistPath, requireRootOwnedFile: false)
        let myUID = geteuid()
        let consoleUID: uid_t = (myUID >= 500) ? myUID : 501

        return IPCServer(
            socketPath: socketPath,
            authorizer: authorizer,
            consoleUIDProvider: { consoleUID }
        ) { req, _ in
            switch req.command {
            case "hello", "ping":
                return IPCResponse(ok: true, message: "pong", handshake: controller.handshake())
            case "status":
                return IPCResponse(ok: true, handshake: controller.handshake(), status: controller.status(daemonRunning: true))
            case "set_mode":
                guard let mode = req.controlMode else {
                    return IPCResponse(
                        ok: false,
                        errorCode: IPCErrorCode.missingParameter,
                        error: "Missing required 'controlMode' parameter.",
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
                do {
                    let st = try controller.setMode(
                        mode,
                        overrideMinPercent: req.minBatteryPercent,
                        overrideMaxPercent: req.maxBatteryPercent,
                        overrideNormalMaxPercent: req.normalMaxBatteryPercent,
                        overrideNormalCeilingEnabled: req.normalCeilingEnabled,
                        overrideClamshell: req.clamshellKeepAwake,
                        expectedInstanceId: req.expectedInstanceId,
                        expectedStateRev: req.expectedStateRev
                    )
                    return IPCResponse(ok: true, handshake: controller.handshake(), status: st)
                } catch {
                    return makeIPCErrorResponse(
                        error: error,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
            case "set_config":
                do {
                    let st = try controller.updateConfig(
                        minBatteryPercent: req.minBatteryPercent,
                        maxBatteryPercent: req.maxBatteryPercent,
                        normalMaxBatteryPercent: req.normalMaxBatteryPercent,
                        normalCeilingEnabled: req.normalCeilingEnabled,
                        clamshellKeepAwake: req.clamshellKeepAwake,
                        expectedInstanceId: req.expectedInstanceId,
                        expectedStateRev: req.expectedStateRev
                    )
                    return IPCResponse(ok: true, handshake: controller.handshake(), status: st)
                } catch {
                    return makeIPCErrorResponse(
                        error: error,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
            case "force_discharge":
                do {
                    let st = try controller.forceDischarge(
                        expectedInstanceId: req.expectedInstanceId,
                        expectedStateRev: req.expectedStateRev
                    )
                    return IPCResponse(ok: true, handshake: controller.handshake(), status: st)
                } catch {
                    return makeIPCErrorResponse(
                        error: error,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
            case "force_recharge":
                do {
                    let st = try controller.forceRecharge(
                        expectedInstanceId: req.expectedInstanceId,
                        expectedStateRev: req.expectedStateRev
                    )
                    return IPCResponse(ok: true, handshake: controller.handshake(), status: st)
                } catch {
                    return makeIPCErrorResponse(
                        error: error,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
            case "set_enabled":
                guard let enabled = req.enabled else {
                    return IPCResponse(
                        ok: false,
                        errorCode: IPCErrorCode.missingParameter,
                        error: "Missing required 'enabled' parameter.",
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
                do {
                    let st = try controller.setEnabled(
                        enabled,
                        overrideMinPercent: req.minBatteryPercent,
                        overrideMaxPercent: req.maxBatteryPercent,
                        overrideClamshell: req.clamshellKeepAwake,
                        expectedInstanceId: req.expectedInstanceId,
                        expectedStateRev: req.expectedStateRev
                    )
                    return IPCResponse(ok: true, handshake: controller.handshake(), status: st)
                } catch {
                    return makeIPCErrorResponse(
                        error: error,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
            case "toggle":
                do {
                    let st = try controller.toggle(
                        expectedInstanceId: req.expectedInstanceId,
                        expectedStateRev: req.expectedStateRev
                    )
                    return IPCResponse(ok: true, handshake: controller.handshake(), status: st)
                } catch {
                    return makeIPCErrorResponse(
                        error: error,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
            default:
                return IPCResponse(
                    ok: false,
                    errorCode: IPCErrorCode.unknownCommand,
                    error: "Unsupported command: \(req.command)",
                    handshake: controller.handshake(),
                    status: controller.status(daemonRunning: true)
                )
            }
        }
    }

    static func uiDaemonInteractiveSmokeLifecycle() throws {
        let hw = MockHardware()
        hw.telemetry.chargeInhibitAvailable = true
        hw.telemetry.chargeInhibitKey = "CHTE"
        hw.telemetry.batteryPercent = 75
        hw.telemetry.batteryTempC = 30.0
        hw.telemetry.batteryWatts = 30.0
        hw.telemetry.adapterWatts = 45.0
        hw.telemetry.systemLoadWatts = 15.0

        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-smoke-sg-\(UUID().uuidString).json"
        let allowPath = NSTemporaryDirectory() + "md-smoke-allow-\(UUID().uuidString).json"
        let sockPath = "/tmp/md-smoke-\(UUID().uuidString.prefix(8)).sock"
        defer {
            try? FileManager.default.removeItem(atPath: snap)
            try? FileManager.default.removeItem(atPath: allowPath)
            unlink(sockPath)
        }

        var currentThermal: ProcessInfo.ThermalState = .nominal
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(
                minBatteryPercent: 20,
                maxBatteryPercent: 80,
                normalMaxBatteryPercent: 90,
                clamshellKeepAwake: true
            )),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore(),
            daemonBuildId: BuildVersion.version,
            daemonSourceHash: BuildVersion.version,
            instanceId: "smoke-inst-1",
            thermalStateProvider: { currentThermal }
        )
        ctrl.startup()

        let server = try makeInteractiveSmokeDaemonServer(
            controller: ctrl,
            socketPath: sockPath,
            allowlistPath: allowPath
        )
        try server.start()
        defer { server.stop() }

        let client = IPCClient(socketPath: sockPath, keepAlive: true, expectedServerUID: geteuid())
        defer { client.close() }

        func assertMatchesDaemon(_ uiStatus: PowerStatus, label: String) {
            let daemonStatus = ctrl.status(daemonRunning: true)
            check(uiStatus.apiVersion == 2 && uiStatus.instanceId == "smoke-inst-1", "\(label): v2 handshake metadata matches")
            check(uiStatus.displayControlMode == daemonStatus.displayControlMode, "\(label): displayControlMode matches daemon")
            check(uiStatus.controlMode == daemonStatus.controlMode, "\(label): controlMode matches daemon")
            check(uiStatus.cyclePhase == daemonStatus.cyclePhase, "\(label): cyclePhase matches daemon")
            check(uiStatus.physicalPowerFlow == daemonStatus.physicalPowerFlow, "\(label): physicalPowerFlow matches daemon")
            check(uiStatus.isEffectivelyCharging == daemonStatus.isEffectivelyCharging, "\(label): chargingEnabled matches daemon")
            check(uiStatus.adapterBlocked == daemonStatus.adapterBlocked && uiStatus.adapterBlocked == hw.telemetry.adapterBlocked, "\(label): acBlocked matches daemon & hardware")
            check(uiStatus.chargeInhibited == daemonStatus.chargeInhibited && uiStatus.chargeInhibited == hw.telemetry.chargeInhibited, "\(label): chargeInhibited matches daemon & hardware")
            check(uiStatus.maxBatteryPercent - uiStatus.minBatteryPercent >= 20, "\(label): range invariant max - min >= 20 holds")
            check(uiStatus.clamshellSleepDisplayState == daemonStatus.clamshellSleepDisplayState, "\(label): clamshellSleepDisplayState matches daemon")
            check(uiStatus.autoRestoredReason == daemonStatus.autoRestoredReason, "\(label): autoRestoredReason matches daemon")
        }

        // 1. Handshake + initial Normal Ceiling charging state
        let hs = try client.hello()
        check(hs.apiVersion == 2 && hs.keepAlive == true && hs.instanceId == "smoke-inst-1", "persistent UI client negotiated v2 keep-alive")

        let initResp = try client.send(IPCRequest(command: "status"))
        guard initResp.ok, let stInit = initResp.status else {
            check(false, "initial status must succeed")
            return
        }
        assertMatchesDaemon(stInit, label: "normal-ceiling-charging")
        check(
            stInit.displayControlMode == .normalCeiling
                && stInit.cyclePhase == .idle
                && stInit.normalCeilingEnabled
                && !stInit.normalCeilingActive
                && stInit.isEffectivelyCharging
                && !stInit.adapterBlocked
                && stInit.physicalPowerFlow == .chargingOrHoldingAC
                && stInit.sleepDisabledActive
                && stInit.sleepGuardHeldByUs
                && stInit.clamshellSleepDisplayState == .activeManaged,
            "initial normal ceiling charging reflects AC green flow and active 24/7 clamshell keep-awake"
        )

        func fetchLiveStatus(_ label: String) throws -> PowerStatus {
            let resp = try client.send(IPCRequest(command: "status"))
            guard resp.ok, let st = resp.status else {
                throw NSError(domain: "WatchdogTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "status failed at \(label): \(resp.error ?? "nil")"])
            }
            return st
        }

        // Normal ceiling reaches 90% -> passthrough AC hold (chargeInhibited=true, chargingEnabled=false, green AC flow)
        hw.telemetry.batteryPercent = 90
        hw.telemetry.batteryWatts = 0.0
        check(ctrl.reconcileTick() == .normalCeilingHoldingPassthrough, "normal ceiling engages passthrough hold at 90%")
        let stNormHold = try fetchLiveStatus("normal-ceiling-holding")
        assertMatchesDaemon(stNormHold, label: "normal-ceiling-holding")
        check(
            stNormHold.displayControlMode == .normalCeiling
                && stNormHold.normalCeilingActive
                && stNormHold.chargeInhibited
                && !stNormHold.adapterBlocked
                && !stNormHold.isEffectivelyCharging
                && stNormHold.physicalPowerFlow == .chargingOrHoldingAC,
            "normal ceiling passthrough hold reflects AC hold with charging inhibited"
        )

        // Interactive set_config updates normalMax from 90% -> 85% with optimistic concurrency
        let setCapResp = try client.send(IPCRequest(
            command: "set_config",
            normalMaxBatteryPercent: 85,
            expectedInstanceId: stNormHold.instanceId,
            expectedStateRev: stNormHold.stateRev
        ))
        guard setCapResp.ok, let stCap85 = setCapResp.status else {
            check(false, "set_config normalMax=85 must succeed")
            return
        }
        assertMatchesDaemon(stCap85, label: "normal-ceiling-updated-85")
        check(stCap85.normalMaxBatteryPercent == 85 && stCap85.stateRev > stNormHold.stateRev, "normalMax updated to 85% and stateRev incremented")

        // Stale stateRev rejected cleanly with localized EN/ZH messages
        let staleResp = try client.send(IPCRequest(
            command: "set_mode",
            controlMode: .managed,
            expectedInstanceId: stNormHold.instanceId,
            expectedStateRev: stNormHold.stateRev
        ))
        check(!staleResp.ok && staleResp.errorCode == IPCErrorCode.staleStateRevision, "stale stateRev rejected over IPC")
        let staleEN = localizedErrorMessage(code: staleResp.errorCode, fallback: staleResp.error, lang: .en)
        let staleZH = localizedErrorMessage(code: staleResp.errorCode, fallback: staleResp.error, lang: .zh)
        check(!staleEN.isEmpty && !hasCJK(staleEN) && hasCJK(staleZH), "stale revision error localizes cleanly in EN and ZH")

        // 2. Interactive switch to Range Cycling -> Discharging
        hw.telemetry.batteryPercent = 70
        ctrl.invalidateStatusCache()
        let preManaged = try fetchLiveStatus("pre-managed")
        let managedResp = try client.send(IPCRequest(
            command: "set_mode",
            controlMode: .managed,
            expectedInstanceId: preManaged.instanceId,
            expectedStateRev: preManaged.stateRev
        ))
        guard managedResp.ok, let stDis = managedResp.status else {
            check(false, "set_mode(.managed) must succeed")
            return
        }
        assertMatchesDaemon(stDis, label: "managed-discharging")
        check(
            stDis.displayControlMode == .managed
                && stDis.cyclePhase == .discharging
                && stDis.adapterBlocked
                && !stDis.chargeInhibited
                && !stDis.isEffectivelyCharging
                && stDis.physicalPowerFlow == .dischargingOrBlocked
                && stDis.sleepDisabledActive
                && stDis.sleepGuardHeldByUs
                && stDis.clamshellSleepDisplayState == .activeManaged,
            "managed discharging blocks AC, engages SleepGuard, and reports dischargingOrBlocked"
        )

        // 3. Floor hit -> Recharging -> Ceiling hit -> Holding -> manual force_recharge -> manual force_discharge
        hw.telemetry.batteryPercent = 20
        check(ctrl.reconcileTick() == .autoRestoredLowBattery(percent: 20), "hits 20% floor")
        let stFloor = try fetchLiveStatus("managed-recharging-floor")
        assertMatchesDaemon(stFloor, label: "managed-recharging-floor")
        check(
            stFloor.cyclePhase == .recharging
                && !stFloor.adapterBlocked
                && stFloor.isEffectivelyCharging
                && stFloor.physicalPowerFlow == .chargingOrHoldingAC
                && stFloor.cycleTransition == "hit_floor"
                && stFloor.autoRestoredReason == "low_battery_floor"
                && stFloor.sleepDisabledActive
                && stFloor.sleepGuardHeldByUs
                && stFloor.clamshellSleepDisplayState == .activeManaged,
            "floor hit transitions to recharging, restores AC, and retains 24/7 SleepGuard"
        )

        hw.telemetry.batteryPercent = 80
        hw.telemetry.batteryWatts = 0.0
        check(ctrl.reconcileTick() == .holdingCeilingPassthrough, "reaches 80% ceiling and enters holding")
        let stHold = try fetchLiveStatus("managed-holding-ceiling")
        assertMatchesDaemon(stHold, label: "managed-holding-ceiling")
        check(
            stHold.cyclePhase == .holding
                && stHold.chargeInhibited
                && !stHold.adapterBlocked
                && !stHold.isEffectivelyCharging
                && stHold.physicalPowerFlow == .chargingOrHoldingAC
                && stHold.ceilingMode == "passthrough",
            "ceiling holding inhibits charging while keeping AC passthrough green flow"
        )

        // Drop below ceiling and invoke interactive force_recharge over IPC
        hw.telemetry.batteryPercent = 65
        hw.telemetry.batteryWatts = 30.0
        ctrl.invalidateStatusCache()
        let preRech = try fetchLiveStatus("pre-manual-recharge")
        let rechResp = try client.send(IPCRequest(
            command: "force_recharge",
            expectedInstanceId: preRech.instanceId,
            expectedStateRev: preRech.stateRev
        ))
        guard rechResp.ok, let stManualRech = rechResp.status else {
            check(false, "force_recharge from holding must succeed")
            return
        }
        assertMatchesDaemon(stManualRech, label: "managed-manual-recharge")
        check(
            stManualRech.cyclePhase == .recharging
                && !stManualRech.chargeInhibited
                && !stManualRech.adapterBlocked
                && stManualRech.isEffectivelyCharging
                && stManualRech.physicalPowerFlow == .chargingOrHoldingAC
                && stManualRech.cycleTransition == "manual_recharge"
                && stManualRech.autoRestoredReason == nil,
            "interactive force_recharge clears charge inhibit and records manual_recharge"
        )

        // Invoke interactive force_discharge over IPC
        let disResp = try client.send(IPCRequest(
            command: "force_discharge",
            expectedInstanceId: stManualRech.instanceId,
            expectedStateRev: stManualRech.stateRev
        ))
        guard disResp.ok, let stManualDis = disResp.status else {
            check(false, "force_discharge must succeed")
            return
        }
        assertMatchesDaemon(stManualDis, label: "managed-manual-discharge")
        check(
            stManualDis.cyclePhase == .discharging
                && stManualDis.adapterBlocked
                && !stManualDis.isEffectivelyCharging
                && stManualDis.physicalPowerFlow == .dischargingOrBlocked
                && stManualDis.cycleTransition == "manual_discharge",
            "interactive force_discharge blocks AC and records manual_discharge"
        )

        // 4. Thermal cutoff (>= 45°C) + interactive lockout error reflection at 43°C
        hw.telemetry.batteryTempC = 45.5
        check(ctrl.reconcileTick() == .autoRestoredThermalSafety, "45.5°C triggers thermal safety cutoff")
        let stThermal = try fetchLiveStatus("thermal-cutoff")
        assertMatchesDaemon(stThermal, label: "thermal-cutoff")
        check(
            stThermal.cyclePhase == .recharging
                && !stThermal.adapterBlocked
                && !stThermal.chargeInhibited
                && !stThermal.sleepDisabledActive
                && !stThermal.sleepGuardHeldByUs
                && stThermal.isEffectivelyCharging
                && stThermal.physicalPowerFlow == .chargingOrHoldingAC
                && stThermal.autoRestoredReason == "thermal_safety",
            "thermal cutoff unblocks AC, releases SleepGuard, and publishes autoRestoredReason=thermal_safety"
        )

        hw.telemetry.batteryTempC = 43.0
        let lockedResp = try client.send(IPCRequest(
            command: "force_discharge",
            expectedInstanceId: stThermal.instanceId,
            expectedStateRev: stThermal.stateRev
        ))
        check(!lockedResp.ok && lockedResp.errorCode == IPCErrorCode.thermalLockout, "force_discharge during 43°C thermal hysteresis returns thermal_lockout")
        let thermalEN = localizedErrorMessage(code: lockedResp.errorCode, fallback: lockedResp.error, lang: .en)
        let thermalZH = localizedErrorMessage(code: lockedResp.errorCode, fallback: lockedResp.error, lang: .zh)
        check(!thermalEN.isEmpty && !hasCJK(thermalEN) && thermalEN.contains("41°C"), "thermal_lockout EN text is clean and cites 41°C threshold")
        check(hasCJK(thermalZH) && thermalZH.contains("41°C"), "thermal_lockout ZH text is localized and cites 41°C threshold")
        check(!hw.telemetry.adapterBlocked, "rejected force_discharge leaves AC unblocked")

        // 5. Cool-down recovery (2 consecutive <= 41°C samples) + verify lockout cleared + interactive Restore (Off -> Full -> Normal Ceiling)
        hw.telemetry.batteryTempC = 39.5
        currentThermal = .nominal
        _ = ctrl.reconcileTick()
        _ = ctrl.reconcileTick()
        let postCool = try fetchLiveStatus("post-cooldown")
        let unlockedResp = try client.send(IPCRequest(
            command: "force_discharge",
            expectedInstanceId: postCool.instanceId,
            expectedStateRev: postCool.stateRev
        ))
        guard unlockedResp.ok, let stUnlocked = unlockedResp.status else {
            check(false, "force_discharge after 2 cool-down samples must succeed once thermal lockout clears")
            return
        }
        check(stUnlocked.cyclePhase == .discharging && stUnlocked.adapterBlocked, "cool-down cleared thermal lockout and resumed discharging")

        let offResp = try client.send(IPCRequest(
            command: "set_enabled",
            enabled: false,
            expectedInstanceId: stUnlocked.instanceId,
            expectedStateRev: stUnlocked.stateRev
        ))
        guard offResp.ok, let stOff = offResp.status else {
            check(false, "set_enabled(false) restore must succeed")
            return
        }
        assertMatchesDaemon(stOff, label: "restored-off")
        check(
            stOff.displayControlMode == .off
                && stOff.controlOff
                && stOff.controlMode == .normal
                && stOff.cyclePhase == .idle
                && !stOff.normalCeilingEnabled
                && !stOff.normalCeilingActive
                && !stOff.adapterBlocked
                && !stOff.chargeInhibited
                && stOff.sleepDisabledActive
                && stOff.sleepGuardHeldByUs
                && stOff.isEffectivelyCharging
                && stOff.physicalPowerFlow == .chargingOrHoldingAC,
            "interactive restore returns to system default charging (.off) while retaining 24/7 keep-awake"
        )

        let fullResp = try client.send(IPCRequest(
            command: "set_mode",
            controlMode: .normal,
            normalCeilingEnabled: false,
            expectedInstanceId: stOff.instanceId,
            expectedStateRev: stOff.stateRev
        ))
        guard fullResp.ok, let stFull = fullResp.status else {
            check(false, "set_mode(.normal, ceiling=false) must enter .full")
            return
        }
        assertMatchesDaemon(stFull, label: "restored-full")
        check(stFull.displayControlMode == .full && !stFull.controlOff && !stFull.normalCeilingEnabled, "switched cleanly from .off to .full")

        let reCeilingResp = try client.send(IPCRequest(
            command: "set_mode",
            controlMode: .normal,
            normalCeilingEnabled: true,
            expectedInstanceId: stFull.instanceId,
            expectedStateRev: stFull.stateRev
        ))
        guard reCeilingResp.ok, let stReCeiling = reCeilingResp.status else {
            check(false, "set_mode(.normal, ceiling=true) must re-enter .normalCeiling")
            return
        }
        assertMatchesDaemon(stReCeiling, label: "re-enabled-normal-ceiling")
        check(stReCeiling.displayControlMode == .normalCeiling && stReCeiling.normalMaxBatteryPercent == 85, "re-enabling Charge Limit restores saved 85% limit")
    }

    static func uiStateReflectionContractAndRangeValidation() throws {
        let hw = MockHardware()
        hw.telemetry.chargeInhibitAvailable = true
        hw.telemetry.chargeInhibitKey = "CHTE"
        hw.telemetry.batteryPercent = 60
        hw.telemetry.batteryWatts = 24.0

        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-ui-sg-\(UUID().uuidString).json"
        let allowPath = NSTemporaryDirectory() + "md-ui-allow-\(UUID().uuidString).json"
        let sockPath = "/tmp/md-ui-\(UUID().uuidString.prefix(8)).sock"
        defer {
            try? FileManager.default.removeItem(atPath: snap)
            try? FileManager.default.removeItem(atPath: allowPath)
            unlink(sockPath)
        }

        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap),
            configStore: InMemoryConfigStore(AppConfig(
                minBatteryPercent: 20,
                maxBatteryPercent: 80,
                normalMaxBatteryPercent: 90,
                clamshellKeepAwake: false
            )),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore(),
            instanceId: "ui-contract-1",
            thermalStateProvider: { .nominal }
        )
        ctrl.startup()

        let server = try makeInteractiveSmokeDaemonServer(
            controller: ctrl,
            socketPath: sockPath,
            allowlistPath: allowPath
        )
        try server.start()
        defer { server.stop() }

        let client = IPCClient(socketPath: sockPath, keepAlive: true, expectedServerUID: geteuid())
        defer { client.close() }

        // 1. Invalid range inputs rejected over live IPC with localized EN (zero CJK) & ZH messages and zero daemon drift
        let invalidRanges: [(Int, Int, String)] = [
            (65, 80, "gap 15 < 20"),
            (5, 50, "min 5 < 10"),
            (81, 100, "min 81 > 80"),
            (10, 29, "max 29 < 30"),
            (40, 59, "gap 19 < 20")
        ]
        for (minP, maxP, reason) in invalidRanges {
            check(!AppConfig.isValidRange(min: minP, max: maxP), "AppConfig.isValidRange rejects \(reason)")
            let resp = try client.send(IPCRequest(
                command: "set_config",
                minBatteryPercent: minP,
                maxBatteryPercent: maxP
            ))
            check(!resp.ok && resp.errorCode == IPCErrorCode.invalidBatteryRange, "IPC set_config rejects \(reason)")
            let en = localizedErrorMessage(code: resp.errorCode, fallback: resp.error, lang: .en)
            let zh = localizedErrorMessage(code: resp.errorCode, fallback: resp.error, lang: .zh)
            check(!en.isEmpty && !hasCJK(en) && hasCJK(zh), "invalid_battery_range localizes cleanly for \(reason)")
            let st = ctrl.status()
            check(st.minBatteryPercent == 20 && st.maxBatteryPercent == 80, "daemon config unchanged after rejected \(reason)")
        }

        // 2. Boundary valid range inputs accepted over live IPC and always preserve max - min >= 20
        for (minP, maxP) in [(10, 30), (60, 80), (80, 100), (25, 85)] {
            check(AppConfig.isValidRange(min: minP, max: maxP), "AppConfig.isValidRange accepts [\(minP), \(maxP)]")
            let resp = try client.send(IPCRequest(
                command: "set_config",
                minBatteryPercent: minP,
                maxBatteryPercent: maxP
            ))
            guard resp.ok, let st = resp.status else {
                check(false, "IPC set_config must accept [\(minP), \(maxP)]")
                return
            }
            check(st.minBatteryPercent == minP && st.maxBatteryPercent == maxP && st.maxBatteryPercent - st.minBatteryPercent >= 20, "IPC persisted valid bounds [\(minP), \(maxP)]")
        }

        // 3. Normal charge limit boundary validation (50..100; 100 disables ceiling -> .full)
        for badCap in [0, 49, 101] {
            check(!AppConfig.isValidNormalMaxPercent(badCap), "AppConfig rejects normalMax=\(badCap)")
            let resp = try client.send(IPCRequest(command: "set_config", normalMaxBatteryPercent: badCap))
            check(!resp.ok && resp.errorCode == IPCErrorCode.invalidNormalMaxPercent, "IPC rejects normalMax=\(badCap)")
            let en = localizedErrorMessage(code: resp.errorCode, fallback: resp.error, lang: .en)
            check(!en.isEmpty && !hasCJK(en), "invalid_normal_max_percent EN text has zero CJK")
        }
        let cap50 = try client.send(IPCRequest(command: "set_config", normalMaxBatteryPercent: 50))
        check(cap50.ok && cap50.status?.normalMaxBatteryPercent == 50 && cap50.status?.displayControlMode == .normalCeiling, "normalMax=50 enters .normalCeiling")
        let cap100 = try client.send(IPCRequest(command: "set_config", normalMaxBatteryPercent: 100))
        check(cap100.ok && cap100.status?.normalMaxBatteryPercent == 100 && cap100.status?.displayControlMode == .full && cap100.status?.normalCeilingEnabled == false, "normalMax=100 transitions to .full")

        // 4. Plugged vs Unplugged UI reflection contract across normal/full/off and JSON wire round-trip
        hw.telemetry.externalConnected = false
        hw.telemetry.rawExternalConnected = false
        hw.telemetry.acPresentFlag = false
        hw.telemetry.physicallyPluggedIn = false
        hw.telemetry.acPort = -1
        hw.telemetry.isCharging = false
        hw.telemetry.adapterWatts = 0.0
        hw.telemetry.batteryWatts = -14.0
        ctrl.invalidateStatusCache()

        let stUnpluggedFull = try client.send(IPCRequest(command: "status")).status!
        check(
            stUnpluggedFull.displayControlMode == .full
                && !stUnpluggedFull.isPhysicallyPluggedInHint
                && !stUnpluggedFull.isEffectivelyCharging
                && !stUnpluggedFull.adapterBlocked
                && stUnpluggedFull.physicalPowerFlow == .dischargingOrBlocked,
            "unplugged .full reflects battery drain (not plugged, not charging, dischargingOrBlocked)"
        )

        let stUnpluggedLimit = try client.send(IPCRequest(
            command: "set_mode",
            controlMode: .normal,
            normalMaxBatteryPercent: 80,
            normalCeilingEnabled: true
        )).status!
        check(
            stUnpluggedLimit.displayControlMode == .normalCeiling
                && !stUnpluggedLimit.isPhysicallyPluggedInHint
                && !stUnpluggedLimit.isEffectivelyCharging
                && stUnpluggedLimit.physicalPowerFlow == .dischargingOrBlocked,
            "unplugged .normalCeiling reflects battery drain without AC plug hint"
        )

        let stUnpluggedOff = try client.send(IPCRequest(command: "set_enabled", enabled: false)).status!
        check(
            stUnpluggedOff.displayControlMode == .off
                && !stUnpluggedOff.isPhysicallyPluggedInHint
                && !stUnpluggedOff.isEffectivelyCharging
                && stUnpluggedOff.physicalPowerFlow == .dischargingOrBlocked,
            "unplugged .off reflects battery drain without AC plug hint"
        )

        let wireRoundTrip = try JSONDecoder().decode(PowerStatus.self, from: JSONEncoder().encode(stUnpluggedLimit))
        check(wireRoundTrip == stUnpluggedLimit, "PowerStatus JSON wire round-trip preserves all UI-bound fields identically")
    }

    static func externalSleepPauseNeverSilentlyDropsOrBlocksAC() throws {
        // 1. Exact reproduction: external_sleep_restored -> battery charges to maxBatteryPercent (hit_ceiling)
        //    in CHIE cycling mode must NOT silently wipe autoRestoredReason, must NOT block AC unprotected,
        //    and must NOT fight pmset disablesleep 0.
        let hw = MockHardware()
        hw.telemetry.chargeInhibitAvailable = false
        hw.telemetry.batteryPercent = 60
        hw.telemetry.clamshellClosed = true
        let sb = MockSleepBackend()
        let snap = NSTemporaryDirectory() + "md-ext-ceiling-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snap) }
        let rt = InMemoryRuntimeStateStore()
        var fakeUptime: TimeInterval = 1000.0
        let ctrl = DischargeController(
            hardware: hw,
            sleepGuard: SleepGuard(backend: sb, snapshotPath: snap, bootUUIDProvider: { "BOOT-EXT-CEIL" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, normalMaxBatteryPercent: 80, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rt,
            uptimeProvider: { fakeUptime }
        )

        let stOn = try ctrl.setEnabled(true)
        check(stOn.adapterBlocked && stOn.sleepDisabledActive && stOn.sleepGuardHeldByUs, "initial discharge holds CHIE block and SleepGuard")

        // External tool clears SleepDisabled=0 mid-session
        sb.sleepDisabled = false
        let writesAfterExternal = sb.writeHistory.count
        check(ctrl.reconcileTick() == .autoRestoredExternalSleep, "external clear triggers autoRestoredExternalSleep")
        let stPaused = ctrl.status()
        check(
            !hw.telemetry.adapterBlocked
                && stPaused.cyclePhase == .recharging
                && stPaused.autoRestoredReason == "external_sleep_restored"
                && stPaused.autoRestoredAtPercent == 60
                && !stPaused.sleepDisabledActive
                && rt.stored?.sleepGuardPausedByExternalClear == true
                && sb.writeHistory.count == writesAfterExternal,
            "external clear restores CHIE=0x00, persists pause flag, and records external_sleep_restored at 60%"
        )

        // Battery charges up to 85% ceiling -> MUST stay in recharging with external_sleep_restored, never zombie-discharge!
        hw.telemetry.batteryPercent = 85
        let outCeiling1 = ctrl.reconcileTick()
        let stCeiling1 = ctrl.status()
        check(
            outCeiling1 == .chargingToCeiling
                && !hw.telemetry.adapterBlocked
                && stCeiling1.cyclePhase == .recharging
                && stCeiling1.cycleTransition == nil
                && stCeiling1.autoRestoredReason == "external_sleep_restored"
                && stCeiling1.autoRestoredAtPercent == 60
                && !stCeiling1.sleepDisabledActive
                && sb.writeHistory.count == writesAfterExternal,
            "hit_ceiling while paused by external clear must NOT wipe autoRestoredReason, block AC, or fight pmset"
        )
        let savesAfterCeiling1 = rt.saveHistory.count
        _ = ctrl.reconcileTick()
        check(
            rt.saveHistory.count == savesAfterCeiling1 && sb.writeHistory.count == writesAfterExternal,
            "repeated ticks at ceiling while paused do not churn runtime_state.json or pmset"
        )

        // 2. Non-clamshell user actions preserve external_sleep_restored and never block AC unprotected
        hw.telemetry.batteryPercent = 75
        let stManualRech = try ctrl.forceRecharge()
        check(
            stManualRech.cycleTransition == "manual_recharge"
                && stManualRech.autoRestoredReason == "external_sleep_restored"
                && !hw.telemetry.adapterBlocked
                && sb.writeHistory.count == writesAfterExternal,
            "forceRecharge preserves external_sleep_restored without re-forcing pmset"
        )

        var forceDischargeThrewExternal = false
        do {
            _ = try ctrl.forceDischarge()
        } catch SleepGuardError.externallyCleared {
            forceDischargeThrewExternal = true
        }
        check(
            forceDischargeThrewExternal
                && !hw.telemetry.adapterBlocked
                && ctrl.status().autoRestoredReason == "external_sleep_restored"
                && sb.writeHistory.count == writesAfterExternal,
            "forceDischarge while plugged and paused fails closed with externallyCleared instead of blocking AC"
        )

        // Switching to normal mode at >= normalMaxBatteryPercent (CHIE sailing) must NOT block AC or hide pause reason
        hw.telemetry.batteryPercent = 85
        let stNormal = try ctrl.setMode(.normal)
        check(
            stNormal.controlMode == .normal
                && !stNormal.normalCeilingActive
                && !hw.telemetry.adapterBlocked
                && stNormal.autoRestoredReason == "external_sleep_restored"
                && sb.writeHistory.count == writesAfterExternal,
            "setMode(.normal) skips CHIE sailing while paused and preserves external_sleep_restored"
        )
        fakeUptime += 120.0
        _ = ctrl.reconcileTick()
        check(
            !hw.telemetry.adapterBlocked
                && !ctrl.status().normalCeilingActive
                && ctrl.status().autoRestoredReason == "external_sleep_restored"
                && sb.writeHistory.count == writesAfterExternal,
            "normal CHIE sailing reconcile stays non-blocking and visible while paused"
        )

        // Switching to controlOff preserves external_sleep_restored while 24/7 clamshellKeepAwake is still on
        let stOff = try ctrl.setEnabled(false)
        check(
            stOff.controlOff
                && stOff.autoRestoredReason == "external_sleep_restored"
                && sb.writeHistory.count == writesAfterExternal,
            "controlOff preserves external_sleep_restored without fighting pmset"
        )

        // 3. Passthrough charge inhibit (no AC block) still works while keeping external_sleep_restored visible
        _ = try ctrl.setMode(.normal, overrideNormalCeilingEnabled: true)
        hw.telemetry.chargeInhibitAvailable = true
        hw.telemetry.batteryPercent = 85
        let outPassthrough = ctrl.reconcileTick()
        let stPassthrough = ctrl.status()
        check(
            outPassthrough == .normalCeilingHoldingPassthrough
                && hw.telemetry.chargeInhibited
                && !hw.telemetry.adapterBlocked
                && stPassthrough.autoRestoredReason == "external_sleep_restored"
                && sb.writeHistory.count == writesAfterExternal,
            "passthrough charge limit still functions while external_sleep_restored remains visible"
        )
        hw.telemetry.chargeInhibited = false
        hw.telemetry.chargeInhibitAvailable = false

        // 4. Pause flag survives daemon restart even when thermal_safety temporarily overrides autoRestoredReason
        let rtTherm = InMemoryRuntimeStateStore()
        let sbTherm = MockSleepBackend()
        let snapTherm = NSTemporaryDirectory() + "md-ext-therm-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snapTherm) }
        let hwTherm = MockHardware()
        hwTherm.telemetry.batteryPercent = 70
        let ctrlT1 = DischargeController(
            hardware: hwTherm,
            sleepGuard: SleepGuard(backend: sbTherm, snapshotPath: snapTherm, bootUUIDProvider: { "BOOT-EXT-T" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, normalMaxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtTherm
        )
        ctrlT1.startup()
        check(sbTherm.sleepDisabled == true, "initial 24/7 SleepGuard held before external clear")
        sbTherm.sleepDisabled = false
        let writesTherm = sbTherm.writeHistory.count
        check(ctrlT1.reconcileTick() == .autoRestoredExternalSleep, "external clear paused ctrlT1")
        // Simulate thermal_safety overwriting autoRestoredReason while sleepGuardPausedByExternalClear is persisted
        rtTherm.stored?.autoRestoredReason = "thermal_safety"
        check(rtTherm.stored?.sleepGuardPausedByExternalClear == true, "RuntimeState persists sleepGuardPausedByExternalClear independently")

        // Backwards-compatible legacy JSON without sleepGuardPausedByExternalClear infers true from external_sleep_restored
        let legacyRTData = #"{"version":1,"controlMode":"managed","cyclePhase":"recharging","pendingRestore":false,"autoRestoredReason":"external_sleep_restored","updatedAtISO":"2026-12-21T00:00:00Z"}"#.data(using: .utf8)!
        let decodedLegacyRT = try JSONDecoder().decode(RuntimeState.self, from: legacyRTData)
        check(decodedLegacyRT.sleepGuardPausedByExternalClear == true, "legacy RuntimeState infers sleepGuardPausedByExternalClear from external_sleep_restored")

        let ctrlT2 = DischargeController(
            hardware: hwTherm,
            sleepGuard: SleepGuard(backend: sbTherm, snapshotPath: snapTherm, bootUUIDProvider: { "BOOT-EXT-T" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, normalMaxBatteryPercent: 100, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: rtTherm
        )
        ctrlT2.startup()
        hwTherm.telemetry.batteryTempC = 38.0
        _ = ctrlT2.reconcileTick()
        _ = ctrlT2.reconcileTick() // Thermal hysteresis cleared; sleepGuard must STILL remain paused!
        check(
            !sbTherm.sleepDisabled && sbTherm.writeHistory.count == writesTherm,
            "restarted daemon keeps external-clear pause after thermal_safety cools down"
        )
        let stAfterClear = try ctrlT2.forceRecharge()
        check(
            stAfterClear.autoRestoredReason == "external_sleep_restored" && sbTherm.writeHistory.count == writesTherm,
            "clearing transient thermal_safety restores visible external_sleep_restored while paused"
        )

        // 5. Explicit re-enable re-arms SleepGuard and allows hit_ceiling discharge cleanly
        hwTherm.telemetry.batteryPercent = 85
        let stRearmed = try ctrlT2.updateConfig(clamshellKeepAwake: true)
        check(
            stRearmed.sleepDisabledActive
                && stRearmed.sleepGuardHeldByUs
                && stRearmed.autoRestoredReason == nil
                && stRearmed.cyclePhase == .discharging
                && stRearmed.cycleTransition == "hit_ceiling"
                && hwTherm.telemetry.adapterBlocked
                && rtTherm.stored?.sleepGuardPausedByExternalClear == false,
            "explicit clamshellKeepAwake=true re-arms SleepGuard and resumes hit_ceiling discharge safely"
        )

        // 6. Explicit opt-out (clamshellKeepAwake=false) clears pause and allows CHIE cycling intentionally
        sbTherm.sleepDisabled = false
        let writesBeforeOptOut = sbTherm.writeHistory.count
        check(ctrlT2.reconcileTick() == .autoRestoredExternalSleep, "second external clear pauses again")
        let stOptOut = try ctrlT2.updateConfig(clamshellKeepAwake: false)
        check(
            !stOptOut.clamshellKeepAwake
                && stOptOut.autoRestoredReason == nil
                && stOptOut.cyclePhase == .discharging
                && hwTherm.telemetry.adapterBlocked
                && !sbTherm.sleepDisabled
                && sbTherm.writeHistory.count == writesBeforeOptOut,
            "explicit clamshellKeepAwake=false clears pause and allows CHIE cycling without pmset writes"
        )

        // 7. Unplugged discharging + external clear -> plugging AC in must NOT block AC unprotected
        let hwPlug = MockHardware()
        hwPlug.telemetry.batteryPercent = 65
        hwPlug.telemetry.physicallyPluggedIn = false
        hwPlug.telemetry.externalConnected = false
        hwPlug.telemetry.rawExternalConnected = false
        let sbPlug = MockSleepBackend()
        let snapPlug = NSTemporaryDirectory() + "md-ext-plug-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: snapPlug) }
        let ctrlPlug = DischargeController(
            hardware: hwPlug,
            sleepGuard: SleepGuard(backend: sbPlug, snapshotPath: snapPlug, bootUUIDProvider: { "BOOT-EXT-P" }),
            configStore: InMemoryConfigStore(AppConfig(minBatteryPercent: 20, maxBatteryPercent: 85, clamshellKeepAwake: true)),
            handoffStore: InMemoryHandoffStore(),
            runtimeStateStore: InMemoryRuntimeStateStore()
        )
        _ = try ctrlPlug.setEnabled(true)
        check(ctrlPlug.status().cyclePhase == .discharging && !hwPlug.telemetry.adapterBlocked && sbPlug.sleepDisabled, "unplugged managed discharging holds SleepGuard")
        sbPlug.sleepDisabled = false
        let writesPlug = sbPlug.writeHistory.count
        check(ctrlPlug.reconcileTick() == .autoRestoredExternalSleep, "external clear detected while unplugged in discharging")
        hwPlug.telemetry.physicallyPluggedIn = true
        hwPlug.telemetry.externalConnected = true
        hwPlug.telemetry.rawExternalConnected = true
        check(ctrlPlug.reconcileTick() == .autoRestoredExternalSleep, "plugging in while paused refuses to block AC and exits to recharging")
        let stPlugged = ctrlPlug.status()
        check(
            !hwPlug.telemetry.adapterBlocked
                && stPlugged.cyclePhase == .recharging
                && stPlugged.autoRestoredReason == "external_sleep_restored"
                && !sbPlug.sleepDisabled
                && sbPlug.writeHistory.count == writesPlug,
            "plugged-in transition while paused stays on AC with external_sleep_restored and zero pmset writes"
        )
    }
}

#if canImport(XCTest)
final class WatchdogTests: XCTestCase {
    func testEnableBlockingAndAutoReapply() throws { try WatchdogTestCases.enableBlockingAndAutoReapply() }
    func testLowBatteryFloorAndUnknownBatteryFailSafe() throws { try WatchdogTestCases.lowBatteryFloorAndUnknownBatteryFailSafe() }
    func testClamshellFailedRestoreRetainsSleepGuard() throws { try WatchdogTestCases.clamshellFailedRestoreRetainsSleepGuard() }
    func testAmbiguousBlockFailureAndStartupUnreadableAdapter() throws { try WatchdogTestCases.ambiguousBlockFailureAndStartupUnreadableAdapter() }
    func testMonotonicUpgradeHandoffLifecycle() throws { try WatchdogTestCases.monotonicUpgradeHandoffLifecycle() }
    func testRangeValidationRollbackAndCeilingModes() throws { try WatchdogTestCases.rangeValidationRollbackAndCeilingModes() }
    func testLegacyFloorClampingAndWireCompatibility() throws { try WatchdogTestCases.legacyFloorClampingAndWireCompatibility() }
    func testIPCFramingBufferedPostNewlineAndLimits() throws { try WatchdogTestCases.ipcFramingBufferedPostNewlineAndLimits() }
    func testColdBootLowMarginAndHoldingRecovery() throws { try WatchdogTestCases.coldBootLowMarginAndHoldingRecovery() }
    func testPersistedPendingRestoreAndShutdownSemantics() throws { try WatchdogTestCases.persistedPendingRestoreAndShutdownSemantics() }
    func testUpdateConfigImmediateReconcileAndOptimisticConcurrency() throws { try WatchdogTestCases.updateConfigImmediateReconcileAndOptimisticConcurrency() }
    func testNormalModeCeilingAndZeroBlipHandoff() throws { try WatchdogTestCases.normalModeCeilingAndZeroBlipHandoff() }
    func testCDHashPeerAuthorizerAndLiveSocketAuditToken() throws { try WatchdogTestCases.cdhashPeerAuthorizerAndLiveSocketAuditToken() }
    func testThermalCutoffAndHysteresisLockout() throws { try WatchdogTestCases.thermalCutoffAndHysteresisLockout() }
    func testNonClobberingSleepGuardCoexistence() throws { try WatchdogTestCases.nonClobberingSleepGuardCoexistence() }
    func testNonBlockingStatusCacheAndAdaptivePollSchedule() throws { try WatchdogTestCases.nonBlockingStatusCacheAndAdaptivePollSchedule() }
    func testLocalizedErrorCodesZeroCJKInEnglish() throws { try WatchdogTestCases.localizedErrorCodesZeroCJKInEnglish() }
    func testReleaseUpdaterSemVerStatusCodesAndAntiDowngrade() throws { try WatchdogTestCases.releaseUpdaterSemVerStatusCodesAndAntiDowngrade() }
    func testReleaseUpdaterHostPinningAndRedirect() throws { try WatchdogTestCases.releaseUpdaterHostPinningAndRedirect() }
    func testReleaseUpdaterTarSafetyValidation() throws { try WatchdogTestCases.releaseUpdaterTarSafetyValidation() }
    func testFourModeHierarchyPhysicalFlowAndCycleTransitions() throws { try WatchdogTestCases.fourModeHierarchyPhysicalFlowAndCycleTransitions() }
    func testBatteryHealthCalculationAndCodableBackwardsCompat() throws { try WatchdogTestCases.batteryHealthCalculationAndCodableBackwardsCompat() }
    func testCrossModeStepperConfigAndForceRechargeFromHolding() throws { try WatchdogTestCases.crossModeStepperConfigAndForceRechargeFromHolding() }
    func testManualCycleTransitionsAndEffectiveChargingSync() throws { try WatchdogTestCases.manualCycleTransitionsAndEffectiveChargingSync() }
    func testFileStoresRoundTripPermissionsAndSymlinkRejection() throws { try WatchdogTestCases.fileStoresRoundTripPermissionsAndSymlinkRejection() }
    func testApplyUpgradeAuthorizationWireAndFallbackDetection() throws { try WatchdogTestCases.applyUpgradeAuthorizationWireAndFallbackDetection() }
    func testDaemonSelfUpdaterAtomicSwapSecurityAndConcurrency() throws { try WatchdogTestCases.daemonSelfUpdaterAtomicSwapSecurityAndConcurrency() }
    func testUIDaemonInteractiveSmokeLifecycle() throws { try WatchdogTestCases.uiDaemonInteractiveSmokeLifecycle() }
    func testUIStateReflectionContractAndRangeValidation() throws { try WatchdogTestCases.uiStateReflectionContractAndRangeValidation() }
    func testAlwaysOnClamshellKeepAwakeLifecycle() throws { try WatchdogTestCases.alwaysOnClamshellKeepAwakeLifecycle() }
    func testExternalSleepPauseNeverSilentlyDropsOrBlocksAC() throws { try WatchdogTestCases.externalSleepPauseNeverSilentlyDropsOrBlocksAC() }
    func testLiveHardwareReadOnlyProbeIfEnabled() throws { try WatchdogTestCases.liveHardwareReadOnlyProbeIfEnabled() }
}
#elseif canImport(Testing)
@Suite("WatchdogCoreTests", .serialized)
struct WatchdogTests {
    @Test func enableBlockingAndAutoReapply() throws { try WatchdogTestCases.enableBlockingAndAutoReapply() }
    @Test func lowBatteryFloorAndUnknownBatteryFailSafe() throws { try WatchdogTestCases.lowBatteryFloorAndUnknownBatteryFailSafe() }
    @Test func clamshellFailedRestoreRetainsSleepGuard() throws { try WatchdogTestCases.clamshellFailedRestoreRetainsSleepGuard() }
    @Test func ambiguousBlockFailureAndStartupUnreadableAdapter() throws { try WatchdogTestCases.ambiguousBlockFailureAndStartupUnreadableAdapter() }
    @Test func monotonicUpgradeHandoffLifecycle() throws { try WatchdogTestCases.monotonicUpgradeHandoffLifecycle() }
    @Test func rangeValidationRollbackAndCeilingModes() throws { try WatchdogTestCases.rangeValidationRollbackAndCeilingModes() }
    @Test func legacyFloorClampingAndWireCompatibility() throws { try WatchdogTestCases.legacyFloorClampingAndWireCompatibility() }
    @Test func ipcFramingBufferedPostNewlineAndLimits() throws { try WatchdogTestCases.ipcFramingBufferedPostNewlineAndLimits() }
    @Test func coldBootLowMarginAndHoldingRecovery() throws { try WatchdogTestCases.coldBootLowMarginAndHoldingRecovery() }
    @Test func persistedPendingRestoreAndShutdownSemantics() throws { try WatchdogTestCases.persistedPendingRestoreAndShutdownSemantics() }
    @Test func updateConfigImmediateReconcileAndOptimisticConcurrency() throws { try WatchdogTestCases.updateConfigImmediateReconcileAndOptimisticConcurrency() }
    @Test func normalModeCeilingAndZeroBlipHandoff() throws { try WatchdogTestCases.normalModeCeilingAndZeroBlipHandoff() }
    @Test func cdhashPeerAuthorizerAndLiveSocketAuditToken() throws { try WatchdogTestCases.cdhashPeerAuthorizerAndLiveSocketAuditToken() }
    @Test func thermalCutoffAndHysteresisLockout() throws { try WatchdogTestCases.thermalCutoffAndHysteresisLockout() }
    @Test func nonClobberingSleepGuardCoexistence() throws { try WatchdogTestCases.nonClobberingSleepGuardCoexistence() }
    @Test func nonBlockingStatusCacheAndAdaptivePollSchedule() throws { try WatchdogTestCases.nonBlockingStatusCacheAndAdaptivePollSchedule() }
    @Test func localizedErrorCodesZeroCJKInEnglish() throws { try WatchdogTestCases.localizedErrorCodesZeroCJKInEnglish() }
    @Test func releaseUpdaterSemVerStatusCodesAndAntiDowngrade() throws { try WatchdogTestCases.releaseUpdaterSemVerStatusCodesAndAntiDowngrade() }
    @Test func releaseUpdaterHostPinningAndRedirect() throws { try WatchdogTestCases.releaseUpdaterHostPinningAndRedirect() }
    @Test func releaseUpdaterTarSafetyValidation() throws { try WatchdogTestCases.releaseUpdaterTarSafetyValidation() }
    @Test func fourModeHierarchyPhysicalFlowAndCycleTransitions() throws { try WatchdogTestCases.fourModeHierarchyPhysicalFlowAndCycleTransitions() }
    @Test func batteryHealthCalculationAndCodableBackwardsCompat() throws { try WatchdogTestCases.batteryHealthCalculationAndCodableBackwardsCompat() }
    @Test func crossModeStepperConfigAndForceRechargeFromHolding() throws { try WatchdogTestCases.crossModeStepperConfigAndForceRechargeFromHolding() }
    @Test func manualCycleTransitionsAndEffectiveChargingSync() throws { try WatchdogTestCases.manualCycleTransitionsAndEffectiveChargingSync() }
    @Test func fileStoresRoundTripPermissionsAndSymlinkRejection() throws { try WatchdogTestCases.fileStoresRoundTripPermissionsAndSymlinkRejection() }
    @Test func applyUpgradeAuthorizationWireAndFallbackDetection() throws { try WatchdogTestCases.applyUpgradeAuthorizationWireAndFallbackDetection() }
    @Test func daemonSelfUpdaterAtomicSwapSecurityAndConcurrency() throws { try WatchdogTestCases.daemonSelfUpdaterAtomicSwapSecurityAndConcurrency() }
    @Test func uiDaemonInteractiveSmokeLifecycle() throws { try WatchdogTestCases.uiDaemonInteractiveSmokeLifecycle() }
    @Test func uiStateReflectionContractAndRangeValidation() throws { try WatchdogTestCases.uiStateReflectionContractAndRangeValidation() }
    @Test func alwaysOnClamshellKeepAwakeLifecycle() throws { try WatchdogTestCases.alwaysOnClamshellKeepAwakeLifecycle() }
    @Test func externalSleepPauseNeverSilentlyDropsOrBlocksAC() throws { try WatchdogTestCases.externalSleepPauseNeverSilentlyDropsOrBlocksAC() }
    @Test func liveHardwareReadOnlyProbeIfEnabled() throws { try WatchdogTestCases.liveHardwareReadOnlyProbeIfEnabled() }
}
#endif
