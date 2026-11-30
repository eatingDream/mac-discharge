import AppKit
import Foundation
import IPCProtocol

var isReduceMotionEnabled: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}

struct PowerSample: Identifiable {
    let id = UUID()
    let timestamp: Date
    let batteryWatts: Double
}

struct TooltipState: Equatable {
    let id: String
    let text: String
    let anchor: CGRect
}

enum NoticeTone: Equatable {
    case info
    case warning
    case error
}

struct NoticeBanner: Equatable {
    let text: String
    let tone: NoticeTone
}

enum AppUpdateState: Equatable {
    case idle
    case checking
    case upToDate(current: String)
    case noPublishedRelease(current: String)
    case updateAvailable(ReleaseInfo)
    case installing(ReleaseInfo)
    case error(String)
}

final class PanelUIState: ObservableObject {
    @Published var showingSettings: Bool = false
    @Published var hoveredId: String? = nil
    @Published var hoveredBarIndex: Int? = nil
    @Published var tooltip: TooltipState? = nil
    @Published var pendingConfirm: HighImpactAction? = nil
    @Published var dontAskAgainChecked: Bool = false
    @Published var monitorBodyHeight: CGFloat = 387
    @Published var settingsBodyHeight: CGFloat = 393.5
    @Published var availableBodyHeight: CGFloat = 860

    var headerHeight: CGFloat = 38
    var footerHeight: CGFloat = 35

    private var tooltipWorkItem: DispatchWorkItem?

    var targetPanelHeight: CGFloat {
        let bodyH = showingSettings ? settingsBodyHeight : monitorBodyHeight
        return ceil(headerHeight + bodyH + footerHeight)
    }

    var onTargetHeightChanged: ((CGFloat) -> Void)?

    deinit {
        cleanup()
    }

    func cleanup() {
        tooltipWorkItem?.cancel()
        tooltipWorkItem = nil
    }

    func setHovered(_ id: String, _ hovering: Bool) {
        if hovering {
            if hoveredId != id { hoveredId = id }
        } else if hoveredId == id {
            hoveredId = nil
        }
    }

    func setTooltip(id: String, text: String, anchor: CGRect, hovering: Bool) {
        tooltipWorkItem?.cancel()
        tooltipWorkItem = nil

        if hovering {
            let next = TooltipState(id: id, text: text, anchor: anchor)
            if tooltip?.id == id {
                if tooltip != next { tooltip = next }
                return
            }
            let item = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                if self.tooltip != next { self.tooltip = next }
            }
            tooltipWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
        } else if tooltip?.id == id {
            let item = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                if self.tooltip?.id == id { self.tooltip = nil }
            }
            tooltipWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
        }
    }

    func toggleSettings(_ show: Bool) {
        guard showingSettings != show else { return }
        clearTransientState()
        showingSettings = show
        onTargetHeightChanged?(targetPanelHeight)
    }

    func updateHeaderHeight(_ h: CGFloat) {
        guard h > 10, abs(h - headerHeight) >= 0.5 else { return }
        headerHeight = h
        onTargetHeightChanged?(targetPanelHeight)
    }

    func updateFooterHeight(_ h: CGFloat) {
        guard h > 10, abs(h - footerHeight) >= 0.5 else { return }
        footerHeight = h
        onTargetHeightChanged?(targetPanelHeight)
    }

    func updateBodyHeight(_ h: CGFloat, forSettings: Bool) {
        guard h > 20 else { return }
        if forSettings {
            guard abs(h - settingsBodyHeight) >= 0.5 else { return }
            settingsBodyHeight = h
            if showingSettings { onTargetHeightChanged?(targetPanelHeight) }
        } else {
            guard abs(h - monitorBodyHeight) >= 0.5 else { return }
            monitorBodyHeight = h
            if !showingSettings { onTargetHeightChanged?(targetPanelHeight) }
        }
    }

    func updateAvailableBodyHeight(_ h: CGFloat) {
        let clamped = max(100, floor(h))
        guard abs(clamped - availableBodyHeight) >= 0.5 else { return }
        availableBodyHeight = clamped
    }

    func requestConfirm(_ action: HighImpactAction) {
        if pendingConfirm == action {
            clearPendingConfirm()
            return
        }
        dontAskAgainChecked = false
        pendingConfirm = action
    }

    func clearPendingConfirm() {
        pendingConfirm = nil
        dontAskAgainChecked = false
    }

    func clearTransientState() {
        tooltipWorkItem?.cancel()
        tooltipWorkItem = nil
        hoveredId = nil
        hoveredBarIndex = nil
        tooltip = nil
        clearPendingConfirm()
    }
}

final class MonitorViewModel: ObservableObject {
    @Published var status: PowerStatus?
    @Published var history: [PowerSample] = []
    @Published var inlineNotice: NoticeBanner?
    @Published var isBusy: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published var updateState: AppUpdateState = .idle

    @Published private(set) var isPanelVisible: Bool = false
    var onBarStatusUpdated: ((PowerStatus?) -> Void)?
    let prefs: AppPreferences

    private var latestStatus: PowerStatus?
    private var rawHistory: [PowerSample] = []
    private var lastSampleIntWatts: Int?
    private var latestLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var powerStateObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    // Opt-in persistent keep-alive socket; automatically falls back to single-shot against v1 daemons.
    private let client = IPCClient(keepAlive: true)
    private let pollQueue = DispatchQueue(label: "com.macdischarge.menubar.poll")
    private let updateQueue = DispatchQueue(label: "com.macdischarge.menubar.update", qos: .utility)
    private static let lastUpdateCheckKey = "com.macdischarge.lastUpdateCheckAt"
    private static let lastRateLimitAtKey = "com.macdischarge.lastUpdateRateLimitAt"
    private var timer: Timer?
    private var initialUpdateWorkItem: DispatchWorkItem?
    private var backgroundUpdateTimer: Timer?
    private let maxSamples = 36
    private var isPolling: Bool = false
    private var pendingForcedRefresh: Bool = false
    private var isSleeping: Bool = false

    var currentStatusSnapshot: PowerStatus? {
        latestStatus ?? status
    }

    init(prefs: AppPreferences) {
        self.prefs = prefs
        self.launchAtLogin = Self.checkLaunchAtLogin()
        self.latestLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        self.isLowPowerMode = self.latestLowPowerMode

        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            let lpm = ProcessInfo.processInfo.isLowPowerModeEnabled
            self.latestLowPowerMode = lpm
            if self.isPanelVisible && self.isLowPowerMode != lpm {
                self.isLowPowerMode = lpm
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepNames: [Notification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification
        ]
        for name in sleepNames {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.pausePollingForSleep()
            })
        }
        let wakeNames: [Notification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification
        ]
        for name in wakeNames {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.resumePollingFromWake()
            })
        }

        prefs.onAutoUpdateChanged = { [weak self] enabled in
            guard let self = self else { return }
            if enabled {
                if case .updateAvailable = self.updateState {
                    self.installAvailableUpdate(automatic: true)
                } else {
                    self.checkForUpdatesIfDue()
                }
            }
        }

        refresh()
        rescheduleTimer()
        scheduleBackgroundUpdateChecks(includeInitialDelay: true)
    }

    deinit {
        stop()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        cancelBackgroundUpdateChecks()
        if let obs = powerStateObserver {
            NotificationCenter.default.removeObserver(obs)
            powerStateObserver = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        client.close()
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        rescheduleTimer()
        if visible {
            syncPublishedSnapshot()
            refresh(force: true)
        }
    }

    private func rescheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard !isSleeping else { return }

        let interval: TimeInterval = isPanelVisible ? 1.0 : 5.0
        let tolerance: TimeInterval = isPanelVisible ? 0.15 : 1.5
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    private func pausePollingForSleep() {
        guard !isSleeping else { return }
        isSleeping = true
        timer?.invalidate()
        timer = nil
        cancelBackgroundUpdateChecks()
    }

    private func resumePollingFromWake() {
        isSleeping = false
        rescheduleTimer()
        refresh(force: true)
        scheduleBackgroundUpdateChecks(includeInitialDelay: false)
        if prefs.autoUpdateEnabled && isBackgroundUpdateDue() {
            scheduleDeferredUpdateCheck(afterSeconds: 15)
        }
    }

    private func cancelBackgroundUpdateChecks() {
        initialUpdateWorkItem?.cancel()
        initialUpdateWorkItem = nil
        backgroundUpdateTimer?.invalidate()
        backgroundUpdateTimer = nil
    }

    private func scheduleDeferredUpdateCheck(afterSeconds delay: TimeInterval) {
        initialUpdateWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.runBackgroundAutoUpdateTick()
        }
        initialUpdateWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func scheduleBackgroundUpdateChecks(includeInitialDelay: Bool) {
        cancelBackgroundUpdateChecks()
        guard !isSleeping else { return }

        if includeInitialDelay {
            scheduleDeferredUpdateCheck(afterSeconds: ReleaseConstants.initialAutoCheckDelaySeconds)
        }

        let bgTimer = Timer(
            timeInterval: ReleaseConstants.backgroundAutoCheckIntervalSeconds,
            repeats: true
        ) { [weak self] _ in
            self?.runBackgroundAutoUpdateTick()
        }
        bgTimer.tolerance = 300
        RunLoop.main.add(bgTimer, forMode: .common)
        self.backgroundUpdateTimer = bgTimer
    }

    private func isRateLimitActive() -> Bool {
        guard let rateTs = UserDefaults.standard.object(forKey: Self.lastRateLimitAtKey) as? Double else {
            return false
        }
        return Date().timeIntervalSince1970 - rateTs < ReleaseConstants.autoCheckThrottleSeconds
    }

    private func isBackgroundUpdateDue() -> Bool {
        if isRateLimitActive() { return false }
        guard let lastTs = UserDefaults.standard.object(forKey: Self.lastUpdateCheckKey) as? Double else {
            return true
        }
        return Date().timeIntervalSince1970 - lastTs >= ReleaseConstants.autoCheckThrottleSeconds
    }

    private func runBackgroundAutoUpdateTick() {
        guard !isSleeping, prefs.autoUpdateEnabled, !isRateLimitActive() else { return }
        if case .updateAvailable = updateState {
            installAvailableUpdate(automatic: true)
            return
        }
        checkForUpdates(userInitiated: false)
    }

    func syncPublishedSnapshot() {
        assert(Thread.isMainThread)
        if self.status != self.latestStatus {
            self.status = self.latestStatus
        }
        self.history = self.rawHistory
        let lpm = ProcessInfo.processInfo.isLowPowerModeEnabled
        self.latestLowPowerMode = lpm
        if self.isLowPowerMode != lpm {
            self.isLowPowerMode = lpm
        }
    }

    private func applyUpdatedStatus(_ updated: PowerStatus) {
        self.latestStatus = updated
        if self.isPanelVisible && self.status != updated {
            self.status = updated
        }
        self.onBarStatusUpdated?(updated)
    }

    func refresh(force: Bool = false) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.refresh(force: force)
            }
            return
        }
        if isSleeping && !force {
            return
        }
        if isPolling {
            if force { pendingForcedRefresh = true }
            return
        }
        isPolling = true

        pollQueue.async { [weak self] in
            guard let self = self else { return }
            let fetched: PowerStatus?
            do {
                let resp = try self.client.send(IPCRequest(command: "status"), timeoutSec: 2)
                fetched = resp.ok ? resp.status : nil
            } catch {
                fetched = nil
            }
            DispatchQueue.main.async {
                self.isPolling = false
                self.latestStatus = fetched
                if let st = fetched {
                    let curIntWatts = Int(st.batteryWatts.rounded())
                    if self.isPanelVisible || self.lastSampleIntWatts != curIntWatts {
                        self.lastSampleIntWatts = curIntWatts
                        self.rawHistory.append(PowerSample(
                            timestamp: Date(),
                            batteryWatts: st.batteryWatts
                        ))
                        if self.rawHistory.count > self.maxSamples {
                            self.rawHistory.removeFirst(self.rawHistory.count - self.maxSamples)
                        }
                    }
                }
                if self.isPanelVisible {
                    self.syncPublishedSnapshot()
                }
                self.onBarStatusUpdated?(fetched)
                if self.pendingForcedRefresh {
                    self.pendingForcedRefresh = false
                    self.refresh()
                }
            }
        }
    }

    private func localizedResponseError(_ resp: IPCResponse, defaultZh: String, defaultEn: String) -> String {
        let fallback = resp.error ?? prefs.t(defaultZh, defaultEn)
        return localizedErrorMessage(code: resp.errorCode, fallback: fallback, lang: prefs.ipcLang)
    }

    private func localizedCaughtError(_ error: Error) -> String {
        if let ipcErr = error as? IPCError {
            return ipcErr.localizedMessage(lang: prefs.ipcLang)
        }
        return localizedErrorMessage(code: nil, fallback: error.localizedDescription, lang: prefs.ipcLang)
    }

    func setDisplayMode(_ target: DisplayControlMode) {
        guard let st = currentStatusSnapshot, !isBusy else { return }
        if st.displayControlMode == target && !st.pendingRestore {
            return
        }
        let expInst = st.apiVersion >= 2 ? st.instanceId : nil
        let expRev = st.apiVersion >= 2 ? st.stateRev : nil

        let req: IPCRequest
        let errZh: String
        let errEn: String
        switch target {
        case .managed:
            req = IPCRequest(
                command: "set_mode",
                controlMode: .managed,
                expectedInstanceId: expInst,
                expectedStateRev: expRev
            )
            errZh = "切换区间循环失败"
            errEn = "Failed to switch to Range Cycle"
        case .normalCeiling:
            let overrideNormMax: Int? = st.normalMaxBatteryPercent >= 100
                ? AppConstants.defaultNormalMaxBatteryPercent
                : nil
            req = IPCRequest(
                command: "set_mode",
                controlMode: .normal,
                normalMaxBatteryPercent: overrideNormMax,
                normalCeilingEnabled: true,
                expectedInstanceId: expInst,
                expectedStateRev: expRev
            )
            errZh = "启用充电上限失败"
            errEn = "Failed to enable Charge Limit"
        case .full:
            req = IPCRequest(
                command: "set_mode",
                controlMode: .normal,
                normalCeilingEnabled: false,
                expectedInstanceId: expInst,
                expectedStateRev: expRev
            )
            errZh = "切换充满 100% 失败"
            errEn = "Failed to switch to Full 100%"
        case .off:
            req = IPCRequest(
                command: "set_enabled",
                enabled: false,
                expectedInstanceId: expInst,
                expectedStateRev: expRev
            )
            errZh = "停用控电失败"
            errEn = "Failed to turn off control"
        }

        sendControlMutation(req, defaultZh: errZh, defaultEn: errEn)
    }

    func setMode(_ mode: ControlMode) {
        setDisplayMode(mode == .managed ? .managed : .normalCeiling)
    }

    private func sendControlMutation(_ req: IPCRequest, defaultZh: String, defaultEn: String) {
        isBusy = true
        inlineNotice = nil

        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                let resp = try self.client.send(req)
                DispatchQueue.main.async {
                    self.isBusy = false
                    if resp.ok {
                        if let updated = resp.status {
                            self.applyUpdatedStatus(updated)
                        }
                        self.inlineNotice = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refresh(force: true) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.refresh(force: true) }
                    } else {
                        let msg = self.localizedResponseError(resp, defaultZh: defaultZh, defaultEn: defaultEn)
                        self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                        self.refresh(force: true)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.inlineNotice = NoticeBanner(text: self.localizedCaughtError(error), tone: .error)
                    self.refresh(force: true)
                }
            }
        }
    }

    func forceDischarge() {
        guard let st = currentStatusSnapshot, !isBusy else { return }
        guard st.controlMode == .managed,
              (st.cyclePhase == .recharging || st.cyclePhase == .holding),
              !st.pendingRestore,
              st.batteryPercent > st.minBatteryPercent,
              st.adapterControlAvailable else {
            return
        }

        isBusy = true
        inlineNotice = nil
        let expInst = st.apiVersion >= 2 ? st.instanceId : nil
        let expRev = st.apiVersion >= 2 ? st.stateRev : nil

        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                let resp = try self.client.send(IPCRequest(
                    command: "force_discharge",
                    expectedInstanceId: expInst,
                    expectedStateRev: expRev
                ))
                DispatchQueue.main.async {
                    self.isBusy = false
                    if resp.ok {
                        if let updated = resp.status {
                            self.applyUpdatedStatus(updated)
                        }
                        self.inlineNotice = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refresh(force: true) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.refresh(force: true) }
                    } else {
                        let msg = self.localizedResponseError(resp, defaultZh: "立即放电失败", defaultEn: "Failed to start discharge")
                        self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                        self.refresh(force: true)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.inlineNotice = NoticeBanner(text: self.localizedCaughtError(error), tone: .error)
                    self.refresh(force: true)
                }
            }
        }
    }

    func forceRecharge() {
        guard let st = currentStatusSnapshot, !isBusy else { return }
        guard st.controlMode == .managed,
              (st.cyclePhase == .discharging || st.cyclePhase == .holding),
              !st.pendingRestore,
              st.batteryPercent >= 0,
              st.batteryPercent < st.maxBatteryPercent else {
            return
        }

        isBusy = true
        inlineNotice = nil
        let expInst = st.apiVersion >= 2 ? st.instanceId : nil
        let expRev = st.apiVersion >= 2 ? st.stateRev : nil

        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                let resp = try self.client.send(IPCRequest(
                    command: "force_recharge",
                    expectedInstanceId: expInst,
                    expectedStateRev: expRev
                ))
                DispatchQueue.main.async {
                    self.isBusy = false
                    if resp.ok {
                        if let updated = resp.status {
                            self.applyUpdatedStatus(updated)
                        }
                        self.inlineNotice = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refresh(force: true) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.refresh(force: true) }
                    } else {
                        let msg = self.localizedResponseError(resp, defaultZh: "立即回充失败", defaultEn: "Failed to start recharge")
                        self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                        self.refresh(force: true)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.inlineNotice = NoticeBanner(text: self.localizedCaughtError(error), tone: .error)
                    self.refresh(force: true)
                }
            }
        }
    }

    func setRangeConfig(
        minPercent: Int,
        maxPercent: Int,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil
    ) {
        guard let st = currentStatusSnapshot, !isBusy else { return }
        guard AppConfig.isValidRange(min: minPercent, max: maxPercent) else { return }
        let expInst = expectedInstanceId ?? (st.apiVersion >= 2 ? st.instanceId : nil)
        let expRev = expectedStateRev ?? (st.apiVersion >= 2 ? st.stateRev : nil)
        if let expRev = expRev, st.apiVersion >= 2, st.stateRev != expRev {
            refresh(force: true)
            return
        }
        if st.minBatteryPercent == minPercent && st.maxBatteryPercent == maxPercent {
            return
        }
        let req = IPCRequest(
            command: "set_config",
            minBatteryPercent: minPercent,
            maxBatteryPercent: maxPercent,
            expectedInstanceId: expInst,
            expectedStateRev: expRev
        )
        sendControlMutation(req, defaultZh: "设置电量区间失败", defaultEn: "Failed to save battery range")
    }

    func setNormalMaxConfig(
        _ normalMax: Int,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil
    ) {
        guard let st = currentStatusSnapshot, !isBusy else { return }
        guard AppConfig.isValidNormalMaxPercent(normalMax) else { return }
        let expInst = expectedInstanceId ?? (st.apiVersion >= 2 ? st.instanceId : nil)
        let expRev = expectedStateRev ?? (st.apiVersion >= 2 ? st.stateRev : nil)
        if let expRev = expRev, st.apiVersion >= 2, st.stateRev != expRev {
            refresh(force: true)
            return
        }
        if st.normalMaxBatteryPercent == normalMax
            && st.normalCeilingEnabled == (normalMax < 100)
            && !st.controlOff {
            return
        }
        let req = IPCRequest(
            command: "set_config",
            normalMaxBatteryPercent: normalMax,
            expectedInstanceId: expInst,
            expectedStateRev: expRev
        )
        sendControlMutation(req, defaultZh: "设置充电上限失败", defaultEn: "Failed to save charge limit")
    }

    func setRange(
        minPercent: Int,
        maxPercent: Int,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil,
        completion: @escaping (Bool, PowerStatus?, String?) -> Void
    ) {
        inlineNotice = nil
        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                var req = IPCRequest(command: "set_config")
                req.minBatteryPercent = minPercent
                req.maxBatteryPercent = maxPercent
                req.expectedInstanceId = expectedInstanceId
                req.expectedStateRev = expectedStateRev
                let resp = try self.client.send(req, timeoutSec: 3)
                DispatchQueue.main.async {
                    if resp.ok {
                        if let updated = resp.status {
                            self.applyUpdatedStatus(updated)
                        }
                        completion(true, resp.status, nil)
                    } else {
                        let msg = self.localizedResponseError(resp, defaultZh: "设置电量区间失败", defaultEn: "Failed to save battery range")
                        completion(false, nil, msg)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    completion(false, nil, self.localizedCaughtError(error))
                }
            }
        }
    }

    func setNormalCeiling(
        maxPercent: Int,
        enabled: Bool,
        expectedInstanceId: String? = nil,
        expectedStateRev: UInt64? = nil,
        completion: @escaping (Bool, PowerStatus?, String?) -> Void
    ) {
        inlineNotice = nil
        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                var req = IPCRequest(command: "set_config")
                req.normalMaxBatteryPercent = maxPercent
                req.normalCeilingEnabled = enabled
                req.expectedInstanceId = expectedInstanceId
                req.expectedStateRev = expectedStateRev
                let resp = try self.client.send(req, timeoutSec: 3)
                DispatchQueue.main.async {
                    if resp.ok {
                        if let updated = resp.status {
                            self.applyUpdatedStatus(updated)
                        }
                        completion(true, resp.status, nil)
                    } else {
                        let msg = self.localizedResponseError(resp, defaultZh: "设置充电上限失败", defaultEn: "Failed to save charge limit")
                        completion(false, nil, msg)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    completion(false, nil, self.localizedCaughtError(error))
                }
            }
        }
    }

    func setNormalCeilingEnabled(_ enabled: Bool) {
        guard let st = currentStatusSnapshot, !isBusy else { return }
        guard st.controlMode == .normal, !st.pendingRestore else { return }

        isBusy = true
        inlineNotice = nil
        let expInst = st.apiVersion >= 2 ? st.instanceId : nil
        let expRev = st.apiVersion >= 2 ? st.stateRev : nil

        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                var req = IPCRequest(command: "set_config")
                req.normalCeilingEnabled = enabled
                req.expectedInstanceId = expInst
                req.expectedStateRev = expRev
                let resp = try self.client.send(req, timeoutSec: 3)
                DispatchQueue.main.async {
                    self.isBusy = false
                    if resp.ok {
                        if let updated = resp.status {
                            self.applyUpdatedStatus(updated)
                        }
                        self.inlineNotice = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refresh(force: true) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.refresh(force: true) }
                    } else {
                        let msg = self.localizedResponseError(
                            resp,
                            defaultZh: enabled ? "恢复上限保护失败" : "切换充满 100% 失败",
                            defaultEn: enabled ? "Failed to re-enable charge limit" : "Failed to switch to Full 100%"
                        )
                        self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                        self.refresh(force: true)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.inlineNotice = NoticeBanner(text: self.localizedCaughtError(error), tone: .error)
                    self.refresh(force: true)
                }
            }
        }
    }

    func setClamshell(_ enabled: Bool) {
        guard !isBusy else { return }
        isBusy = true
        inlineNotice = nil
        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                let resp = try self.client.send(IPCRequest(command: "set_config", clamshellKeepAwake: enabled))
                DispatchQueue.main.async {
                    self.isBusy = false
                    if resp.ok, let updated = resp.status {
                        self.applyUpdatedStatus(updated)
                    } else {
                        let msg = self.localizedResponseError(resp, defaultZh: "更新合盖保持唤醒失败", defaultEn: "Failed to update Keep Awake Closed")
                        self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.inlineNotice = NoticeBanner(text: self.localizedCaughtError(error), tone: .error)
                }
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let plistPath = Self.launchAgentPlistPath()
        if !enabled {
            try? FileManager.default.removeItem(atPath: plistPath)
        } else {
            let appExecutable = "\(AppConstants.userApplicationsAppPath())/Contents/MacOS/MacDischarge"
            let dir = (plistPath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "Label": AppConstants.launchAgentMenuBarLabel,
                "ProgramArguments": [appExecutable],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: URL(fileURLWithPath: plistPath), options: .atomic)
            }
        }
        self.launchAtLogin = Self.checkLaunchAtLogin()
    }

    func restoreAndQuit() {
        guard !isBusy else { return }
        isBusy = true
        inlineNotice = NoticeBanner(
            text: prefs.t("正在恢复系统默认供电…", "Restoring system default charging…"),
            tone: .info
        )
        pollQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                let resp = try self.client.send(IPCRequest(command: "set_enabled", enabled: false), timeoutSec: 3)
                DispatchQueue.main.async {
                    self.isBusy = false
                    if resp.ok {
                        self.inlineNotice = nil
                        NSApp.terminate(nil)
                    } else {
                        let reason = self.localizedResponseError(resp, defaultZh: "未知错误", defaultEn: "Unknown error")
                        self.inlineNotice = NoticeBanner(
                            text: self.prefs.t("恢复供电失败，未退出：\(reason)", "Failed to restore power (did not quit): \(reason)"),
                            tone: .error
                        )
                        self.refresh(force: true)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    let reason = self.localizedCaughtError(error)
                    self.inlineNotice = NoticeBanner(
                        text: self.prefs.t(
                            "无法连接后台恢复供电，未退出：\(reason)",
                            "Cannot reach daemon to restore power (did not quit): \(reason)"
                        ),
                        tone: .error
                    )
                    self.refresh(force: true)
                }
            }
        }
    }

    func quitOnly() {
        NSApp.terminate(nil)
    }

    func checkForUpdatesIfDue() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.checkForUpdatesIfDue() }
            return
        }
        switch updateState {
        case .checking, .installing:
            return
        case .updateAvailable where prefs.autoUpdateEnabled:
            installAvailableUpdate(automatic: true)
            return
        default:
            break
        }
        guard isBackgroundUpdateDue() else { return }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool = true) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.checkForUpdates(userInitiated: userInitiated) }
            return
        }
        switch updateState {
        case .checking, .installing:
            return
        default:
            break
        }

        updateState = .checking
        if userInitiated {
            inlineNotice = nil
        }

        updateQueue.async { [weak self] in
            guard let self = self else { return }
            do {
                let result = try ReleaseUpdater.checkForUpdate()
                DispatchQueue.main.async {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastUpdateCheckKey)
                    UserDefaults.standard.removeObject(forKey: Self.lastRateLimitAtKey)
                    switch result {
                    case .upToDate(let current, _):
                        self.updateState = .upToDate(current: current)
                    case .noPublishedRelease(let current):
                        self.updateState = .noPublishedRelease(current: current)
                    case .updateAvailable(let info):
                        self.updateState = .updateAvailable(info)
                        if !userInitiated && !self.isSleeping && self.prefs.autoUpdateEnabled {
                            self.installAvailableUpdate(automatic: true)
                        }
                    }
                }
            } catch let err as ReleaseUpdaterError {
                DispatchQueue.main.async {
                    if case .rateLimited = err {
                        let now = Date().timeIntervalSince1970
                        UserDefaults.standard.set(now, forKey: Self.lastUpdateCheckKey)
                        UserDefaults.standard.set(now, forKey: Self.lastRateLimitAtKey)
                    }
                    if userInitiated {
                        self.updateState = .error(err.localizedMessage(lang: self.prefs.ipcLang))
                    } else if case .checking = self.updateState {
                        self.updateState = .idle
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    if userInitiated {
                        self.updateState = .error(self.localizedCaughtError(error))
                    } else if case .checking = self.updateState {
                        self.updateState = .idle
                    }
                }
            }
        }
    }

    func installAvailableUpdate(automatic: Bool = false) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.installAvailableUpdate(automatic: automatic) }
            return
        }
        guard case .updateAvailable(let info) = updateState else { return }
        updateState = .installing(info)
        if !automatic {
            inlineNotice = NoticeBanner(
                text: prefs.t("正在升级至 \(info.tagName)…", "Upgrading to \(info.tagName)…"),
                tone: .info
            )
        }

        updateQueue.async { [weak self] in
            guard let self = self else { return }

            // 1. Try zero-prompt root-daemon self-upgrade first (`v2.4.0+`).
            let upgradeClient = IPCClient(keepAlive: false)
            var useLegacyFallback = false
            do {
                let resp = try upgradeClient.send(IPCRequest(command: "apply_upgrade", noLaunch: false))
                if resp.ok {
                    DispatchQueue.main.async {
                        if let installedTag = resp.upgradedVersion {
                            self.updateState = .upToDate(current: installedTag)
                        } else if resp.message == "no_published_release" {
                            self.updateState = .noPublishedRelease(current: resp.currentVersion ?? "v\(BuildVersion.version)")
                        } else {
                            self.updateState = .upToDate(current: resp.currentVersion ?? "v\(BuildVersion.version)")
                        }
                        self.inlineNotice = nil
                    }
                    return
                }
                if ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(response: resp) {
                    useLegacyFallback = true
                } else {
                    let msg = self.localizedResponseError(
                        resp,
                        defaultZh: "自动升级失败",
                        defaultEn: "Upgrade failed"
                    )
                    DispatchQueue.main.async {
                        self.updateState = .error(msg)
                        if !automatic {
                            self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                        }
                    }
                    return
                }
            } catch {
                if ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(error: error) {
                    useLegacyFallback = true
                } else {
                    let msg = self.localizedCaughtError(error)
                    DispatchQueue.main.async {
                        self.updateState = .error(msg)
                        if !automatic {
                            self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                        }
                    }
                    return
                }
            }

            guard useLegacyFallback else { return }

            // 2. Background automatic checks never pop unsolicited osascript password dialogs;
            //    keep .updateAvailable(info) ready so manual "Upgrade" bootstraps pre-v2.4.0 daemons cleanly.
            if automatic {
                DispatchQueue.main.async {
                    self.updateState = .updateAvailable(info)
                }
                return
            }

            do {
                DispatchQueue.main.async {
                    self.inlineNotice = NoticeBanner(
                        text: self.prefs.t("正在下载并校验 \(info.tagName)…", "Downloading & verifying \(info.tagName)…"),
                        tone: .info
                    )
                }
                let staged = try ReleaseUpdater.stageVerifiedRelease(info)
                DispatchQueue.main.async {
                    self.inlineNotice = NoticeBanner(
                        text: self.prefs.t(
                            "校验通过，请在系统弹窗中完成首次升级授权…",
                            "Verified. Authorize bootstrap upgrade in the system prompt…"
                        ),
                        tone: .info
                    )
                }
                try ReleaseUpdater.runPrivilegedGUIUpgrade(staged: staged, noLaunch: false)
                DispatchQueue.main.async {
                    self.updateState = .upToDate(current: info.tagName)
                    self.inlineNotice = nil
                }
            } catch ReleaseUpdaterError.privilegeCanceled {
                DispatchQueue.main.async {
                    self.updateState = .updateAvailable(info)
                    self.inlineNotice = nil
                }
            } catch let err as ReleaseUpdaterError {
                DispatchQueue.main.async {
                    let msg = err.localizedMessage(lang: self.prefs.ipcLang)
                    self.updateState = .error(msg)
                    self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                }
            } catch {
                DispatchQueue.main.async {
                    let msg = self.localizedCaughtError(error)
                    self.updateState = .error(msg)
                    self.inlineNotice = NoticeBanner(text: msg, tone: .error)
                }
            }
        }
    }

    private static func launchAgentPlistPath() -> String {
        return (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/LaunchAgents/\(AppConstants.launchAgentMenuBarLabel).plist")
    }

    private static func checkLaunchAtLogin() -> Bool {
        return FileManager.default.fileExists(atPath: launchAgentPlistPath())
    }
}
