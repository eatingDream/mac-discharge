import CSMCBridge
import Darwin
import Dispatch
import Foundation
import IPCProtocol
import WatchdogCore

private final class DaemonRuntimeCoordinator {
    let controller: DischargeController
    let server: IPCServer
    private let queue = DispatchQueue(label: "com.macdischarge.daemon.runtime")
    private var reconcileTimer: DispatchSourceTimer?
    private var currentSchedule: PollSchedule?
    private var pendingEventWorkItem: DispatchWorkItem?
    private var signalSources: [DispatchSourceSignal] = []
    private var shuttingDown = false
    private var upgradeRestartScheduled = false

    init(controller: DischargeController, server: IPCServer) {
        self.controller = controller
        self.server = server
    }

    func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            Darwin.signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            src.setEventHandler { [weak self] in
                self?.performGracefulShutdown(signalNumber: sig)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    func startEventLoop() {
        queue.async { [weak self] in
            guard let self = self, !self.shuttingDown else { return }
            self.runReconcileAndRescheduleLocked()
        }
    }

    func notifySystemWake() {
        controller.invalidateStatusCache()
        scheduleCoalescedReconcile(delaySeconds: 0.4)
    }

    func notifyPowerSourceChanged() {
        controller.invalidateStatusCache()
        scheduleCoalescedReconcile(delaySeconds: 0.05)
    }

    func notifyClientMutation() {
        queue.async { [weak self] in
            guard let self = self, !self.shuttingDown else { return }
            self.applyAdaptiveTimerScheduleLocked(forceReset: true)
        }
    }

    private func scheduleCoalescedReconcile(delaySeconds: Double) {
        queue.async { [weak self] in
            guard let self = self, !self.shuttingDown else { return }
            self.pendingEventWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, !self.shuttingDown else { return }
                self.runReconcileAndRescheduleLocked()
            }
            self.pendingEventWorkItem = work
            self.queue.asyncAfter(deadline: .now() + delaySeconds, execute: work)
        }
    }

    private func runReconcileAndRescheduleLocked() {
        guard !shuttingDown else { return }
        let outcome = controller.reconcileTick()
        logOutcome(outcome)
        applyAdaptiveTimerScheduleLocked(forceReset: false)
    }

    private func applyAdaptiveTimerScheduleLocked(forceReset: Bool) {
        guard !shuttingDown else { return }
        let desired = controller.recommendedPollSchedule()
        if !forceReset, reconcileTimer != nil, currentSchedule == desired {
            return
        }

        if reconcileTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in
                self?.runReconcileAndRescheduleLocked()
            }
            reconcileTimer = timer
            timer.schedule(
                deadline: .now() + desired.intervalSeconds,
                repeating: desired.intervalSeconds,
                leeway: .milliseconds(Int(desired.leewaySeconds * 1000.0))
            )
            currentSchedule = desired
            timer.resume()
        } else if let timer = reconcileTimer {
            timer.schedule(
                deadline: .now() + desired.intervalSeconds,
                repeating: desired.intervalSeconds,
                leeway: .milliseconds(Int(desired.leewaySeconds * 1000.0))
            )
            currentSchedule = desired
        }
    }

    private func logOutcome(_ outcome: ReconcileOutcome) {
        switch outcome {
        case .reappliedBlock:
            print("[mac-discharge-daemon] Power reset detected (plug/wake); re-applied AC block")
        case .restoredPending:
            print("[mac-discharge-daemon] Pending AC restoration verified via hardware read-back")
        case .autoRestoredLowBattery(let pct):
            print("[mac-discharge-daemon] Battery reached safety floor (\(pct)%); restored AC charging")
        case .autoRestoredUnknownBattery:
            print("[mac-discharge-daemon] Battery percentage unreadable; restored AC charging safely")
        case .autoRestoredThermalSafety:
            fputs("[mac-discharge-daemon] Thermal safety cutoff triggered; restored AC and released sleep guard\n", stderr)
        case .autoRestoredExternalSleep:
            print("[mac-discharge-daemon] External sleep state cleared; restored AC and exited clamshell discharge")
        case .autoRestoredSleepGuardFailed(let msg):
            fputs("[mac-discharge-daemon] Sleep guard failed; restored AC safely: \(msg)\n", stderr)
        case .resumedCeilingCharge:
            print("[mac-discharge-daemon] Battery dropped below ceiling hysteresis; resumed charging")
        case .cycledToDischarge(let pct):
            print("[mac-discharge-daemon] Battery reached upper limit (\(pct)%); cycled back to discharge")
        case .normalCeilingResumedCharge:
            print("[mac-discharge-daemon] Normal charge limit dropped below hysteresis; resumed charging")
        case .normalCeilingSafetyRestored:
            print("[mac-discharge-daemon] Normal charge limit restored external AC safely")
        case .hardwareError(let msg):
            fputs("[mac-discharge-daemon] Reconcile warning: \(msg)\n", stderr)
        case .idle, .holdingBlock, .standbyUnplugged, .chargingToCeiling,
             .holdingCeilingPassthrough, .holdingCeilingFull,
             .normalCeilingHoldingPassthrough, .normalCeilingSailingBlock:
            break
        }
    }

    func schedulePostUpgradeRestart(appPath: String, consoleUID: uid_t, noLaunch: Bool) {
        queue.async { [weak self] in
            guard let self = self, !self.shuttingDown, !self.upgradeRestartScheduled else { return }
            self.upgradeRestartScheduled = true
            self.queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.performPostUpgradeShutdown(appPath: appPath, consoleUID: consoleUID, noLaunch: noLaunch)
            }
        }
    }

    private func teardownRuntimeSourcesLocked() {
        pendingEventWorkItem?.cancel()
        pendingEventWorkItem = nil

        if let timer = reconcileTimer {
            reconcileTimer = nil
            timer.setEventHandler {}
            timer.cancel()
        }
        for src in signalSources {
            src.setEventHandler {}
            src.cancel()
        }
        signalSources.removeAll()
    }

    private func performPostUpgradeShutdown(appPath: String, consoleUID: uid_t, noLaunch: Bool) {
        guard !shuttingDown else { return }
        shuttingDown = true

        print("[mac-discharge-daemon] completing self-upgrade restart (relaunchApp=\(!noLaunch))...")
        teardownRuntimeSourcesLocked()

        smc_stop_wake_listener()
        server.stop()
        controller.shutdown()
        if !noLaunch {
            DaemonSelfUpdater.relaunchUserMenuBarApp(appPath: appPath, consoleUID: consoleUID)
        }
        fflush(stdout)
        fflush(stderr)
        Darwin.exit(0)
    }

    private func performGracefulShutdown(signalNumber: Int32) {
        guard !shuttingDown else { return }
        shuttingDown = true

        print("[mac-discharge-daemon] received signal \(signalNumber); shutting down safely...")
        teardownRuntimeSourcesLocked()

        smc_stop_wake_listener()
        server.stop()
        controller.shutdown()
        Darwin.exit(0)
    }
}

private var gRuntimeCoordinator: DaemonRuntimeCoordinator?

private func runDaemonMain() -> Int32 {
    setlinebuf(stdout)
    setlinebuf(stderr)

    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--version" {
        print("mac-discharge-daemon version=\(BuildVersion.version) api=\(AppConstants.apiVersion)")
        return 0
    }

    if args.first == "--emergency-restore" {
        guard geteuid() == 0 else {
            fputs("Error: --emergency-restore requires root (uid 0) privileges.\n", stderr)
            return 1
        }
        do {
            let hw = try LiveSMCHardwareBackend()
            try hw.setAdapterBlocked(false)
            let telem = hw.readTelemetry()
            if telem.chargeInhibited {
                try hw.setChargeInhibited(false)
            }
            let sg = SleepGuard(backend: LiveSleepSettingBackend())
            let sleepOK = sg.emergencyRestore()
            FileHandoffStore().clear()
            FileRuntimeStateStore().clear()
            guard sleepOK else {
                fputs("Error: emergency restore could not verify system sleep state without clobbering.\n", stderr)
                return 1
            }
            print("[mac-discharge-daemon] emergency restore verified AC and sleep settings")
            return 0
        } catch {
            fputs("Error: emergency restore failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    guard geteuid() == 0 else {
        fputs("Error: mac-discharge-daemon must be launched as root (LaunchDaemon).\n", stderr)
        return 1
    }

    Darwin.signal(SIGPIPE, SIG_IGN)

    let hardware: LiveSMCHardwareBackend
    do {
        hardware = try LiveSMCHardwareBackend()
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        return 1
    }

    let sleepGuard = SleepGuard(backend: LiveSleepSettingBackend())
    let configStore = FileConfigStore()
    let handoffStore = FileHandoffStore()
    let runtimeStateStore = FileRuntimeStateStore()
    let controller = DischargeController(
        hardware: hardware,
        sleepGuard: sleepGuard,
        configStore: configStore,
        handoffStore: handoffStore,
        runtimeStateStore: runtimeStateStore,
        daemonBuildId: BuildVersion.version,
        daemonSourceHash: BuildVersion.version
    )
    controller.startup()

    let selfUpdater = DaemonSelfUpdater(
        environment: DaemonUpgradeEnvironment(
            prepareUpgradeHandoff: { ttl in
                let st = try controller.prepareForUpgrade(ttlSeconds: ttl)
                gRuntimeCoordinator?.notifyClientMutation()
                return st
            },
            cancelUpgradeHandoff: {
                controller.cancelUpgradeHandoff()
                gRuntimeCoordinator?.notifyClientMutation()
            },
            schedulePostUpgradeRestart: { _, _, _ in
                // Actual restart is triggered in server.onAfterResponseSent after the IPC reply socket is flushed and closed.
            }
        )
    )

    let peerAuthorizer = CDHashPeerAuthorizer()
    let server = IPCServer(authorizer: peerAuthorizer) { req, _ in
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
                gRuntimeCoordinator?.notifyClientMutation()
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
                gRuntimeCoordinator?.notifyClientMutation()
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
                gRuntimeCoordinator?.notifyClientMutation()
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
                gRuntimeCoordinator?.notifyClientMutation()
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
                gRuntimeCoordinator?.notifyClientMutation()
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
                gRuntimeCoordinator?.notifyClientMutation()
                return IPCResponse(ok: true, handshake: controller.handshake(), status: st)
            } catch {
                return makeIPCErrorResponse(
                    error: error,
                    handshake: controller.handshake(),
                    status: controller.status(daemonRunning: true)
                )
            }

        case "prepare_upgrade":
            do {
                let st = try controller.prepareForUpgrade(ttlSeconds: req.handoffTTLSeconds ?? 30)
                gRuntimeCoordinator?.notifyClientMutation()
                return IPCResponse(ok: true, message: "handoff_armed", handshake: controller.handshake(), status: st)
            } catch {
                return makeIPCErrorResponse(
                    error: error,
                    handshake: controller.handshake(),
                    status: controller.status(daemonRunning: true)
                )
            }

        case "restore_and_stop":
            do {
                let st = try controller.restoreAndStop()
                gRuntimeCoordinator?.notifyClientMutation()
                return IPCResponse(ok: true, message: "restored_and_frozen", handshake: controller.handshake(), status: st)
            } catch {
                return makeIPCErrorResponse(
                    error: error,
                    handshake: controller.handshake(),
                    status: controller.status(daemonRunning: true)
                )
            }

        case "apply_upgrade":
            let noLaunch = req.noLaunch ?? false
            do {
                let outcome = try selfUpdater.applyUpgrade(noLaunch: noLaunch)
                switch outcome {
                case .upToDate(let current, let remote):
                    return IPCResponse(
                        ok: true,
                        message: "up_to_date",
                        currentVersion: current,
                        remoteVersion: remote,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                case .noPublishedRelease(let current):
                    return IPCResponse(
                        ok: true,
                        message: "no_published_release",
                        currentVersion: current,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                case .upgraded(let current, let info):
                    return IPCResponse(
                        ok: true,
                        message: "upgraded",
                        currentVersion: current,
                        remoteVersion: info.tagName,
                        upgradedVersion: info.tagName,
                        handshake: controller.handshake(),
                        status: controller.status(daemonRunning: true)
                    )
                }
            } catch let err as ReleaseUpdaterError {
                return IPCResponse(
                    ok: false,
                    errorCode: ReleaseUpdater.ipcErrorCode(for: err),
                    error: err.localizedMessage(lang: .en),
                    handshake: controller.handshake(),
                    status: controller.status(daemonRunning: true)
                )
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

    let coordinator = DaemonRuntimeCoordinator(controller: controller, server: server)
    gRuntimeCoordinator = coordinator
    server.onAfterResponseSent = { [weak coordinator] req, resp in
        guard req.command == "apply_upgrade",
              resp.ok,
              resp.upgradedVersion != nil,
              let pending = selfUpdater.takePendingPostUpgradeRestart() else {
            return
        }
        coordinator?.schedulePostUpgradeRestart(
            appPath: pending.appPath,
            consoleUID: pending.consoleUID,
            noLaunch: pending.noLaunch
        )
    }
    coordinator.installSignalHandlers()

    do {
        try server.start()
    } catch {
        fputs("Error: failed to start IPC server: \(error.localizedDescription)\n", stderr)
        return 1
    }

    _ = smc_start_power_event_listener(
        { _ in
            gRuntimeCoordinator?.notifySystemWake()
        },
        { _ in
            gRuntimeCoordinator?.notifyPowerSourceChanged()
        },
        nil
    )

    coordinator.startEventLoop()
    print("[mac-discharge-daemon] started version=\(BuildVersion.version) api=\(AppConstants.apiVersion) socket=\(AppConstants.socketPath)")
    dispatchMain()
}

exit(runDaemonMain())
