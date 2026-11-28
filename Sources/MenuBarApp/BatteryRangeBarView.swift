import AppKit
import Foundation
import IPCProtocol
import SwiftUI

enum RangeThumb: Equatable {
    case min
    case max
    case normalMax
}

enum RangePhase: Equatable {
    case idle
    case dragging
    case committing
}

final class RangeCtl: ObservableObject {
    static let bodyWidth: CGFloat = 268
    static let innerInset: CGFloat = 2.5
    static let innerWidth: CGFloat = 263
    static let hitHalfWidth: CGFloat = 12
    static let minFloor: Int = AppConstants.minAllowedBatteryPercent
    static let minCeiling: Int = 30

    @Published var phase: RangePhase = .idle
    @Published var active: RangeThumb? = nil
    @Published var grab: CGFloat = 0
    @Published var lMin: Int = AppConstants.defaultMinBatteryPercent
    @Published var lMax: Int = 100
    @Published var lNormalMax: Int = AppConstants.defaultNormalMaxBatteryPercent
    @Published var lNormalCeilingEnabled: Bool = false
    @Published var seq: Int = 0
    @Published var errorFlashThumb: RangeThumb? = nil
    @Published var statusPillError: Bool = false
    @Published var isReverting: Bool = false
    @Published var isHoveringBar: Bool = false

    private var currentMode: ControlMode? = nil
    private var serverMin: Int = AppConstants.defaultMinBatteryPercent
    private var serverMax: Int = 100
    private var serverNormalMax: Int = AppConstants.defaultNormalMaxBatteryPercent
    private var serverNormalCeilingEnabled: Bool = false
    private var dragMode: ControlMode? = nil
    private var dragExpectedStateRev: UInt64? = nil
    private var dragExpectedInstanceId: String? = nil
    private var committingMode: ControlMode? = nil
    private var cursorPushed: Bool = false
    private var hoveringBar: Bool = false
    private var awaitingMidpointDirection: Bool = false
    private var dragStartX: CGFloat = 0
    private var lastDetent: Int? = nil
    private var wasAtClamp: Bool = false

    private var commitTimeoutWorkItem: DispatchWorkItem?
    private var flashClearWorkItem: DispatchWorkItem?
    private var errorPillClearWorkItem: DispatchWorkItem?

    deinit {
        cleanup()
    }

    func cleanup() {
        commitTimeoutWorkItem?.cancel()
        commitTimeoutWorkItem = nil
        flashClearWorkItem?.cancel()
        flashClearWorkItem = nil
        errorPillClearWorkItem?.cancel()
        errorPillClearWorkItem = nil
        popCursorIfNeeded()
    }

    func cancelDrag() {
        seq += 1
        commitTimeoutWorkItem?.cancel()
        commitTimeoutWorkItem = nil
        hoveringBar = false
        if isHoveringBar { isHoveringBar = false }
        popCursorIfNeeded()
        awaitingMidpointDirection = false
        if active != nil { active = nil }
        if grab != 0 { grab = 0 }
        dragMode = nil
        dragExpectedStateRev = nil
        dragExpectedInstanceId = nil
        committingMode = nil
        if isReverting { isReverting = false }
        if lMin != serverMin { lMin = serverMin }
        if lMax != serverMax { lMax = serverMax }
        if lNormalMax != serverNormalMax { lNormalMax = serverNormalMax }
        if lNormalCeilingEnabled != serverNormalCeilingEnabled {
            lNormalCeilingEnabled = serverNormalCeilingEnabled
        }
        if phase != .idle { phase = .idle }
    }

    static func xForPercent(_ pct: Int) -> CGFloat {
        let clamped = max(0, min(100, pct))
        return innerInset + (CGFloat(clamped) / 100.0) * innerWidth
    }

    func shownMin(server: Int) -> Int {
        phase == .idle ? server : lMin
    }

    func shownMax(server: Int) -> Int {
        phase == .idle ? server : lMax
    }

    func shownNormalMax(server: Int) -> Int {
        phase == .idle ? server : lNormalMax
    }

    func shownNormalCeilingEnabled(server: Bool) -> Bool {
        phase == .idle ? server : lNormalCeilingEnabled
    }

    func setHoveringBar(_ hovering: Bool) {
        hoveringBar = hovering
        if isHoveringBar != hovering { isHoveringBar = hovering }
        if hovering {
            pushCursorIfNeeded()
        } else if phase != .dragging {
            popCursorIfNeeded()
        }
    }

    private func pushCursorIfNeeded() {
        guard !cursorPushed else { return }
        NSCursor.resizeLeftRight.push()
        cursorPushed = true
    }

    private func popCursorIfNeeded() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }

    func syncFromPoll(_ status: PowerStatus) {
        serverMin = status.minBatteryPercent
        serverMax = status.maxBatteryPercent
        serverNormalMax = status.normalMaxBatteryPercent
        serverNormalCeilingEnabled = status.normalCeilingEnabled

        if let prevMode = currentMode, prevMode != status.controlMode {
            currentMode = status.controlMode
            cancelDrag()
            return
        }
        currentMode = status.controlMode

        switch phase {
        case .idle:
            if lMin != serverMin { lMin = serverMin }
            if lMax != serverMax { lMax = serverMax }
            if lNormalMax != serverNormalMax { lNormalMax = serverNormalMax }
            if lNormalCeilingEnabled != serverNormalCeilingEnabled {
                lNormalCeilingEnabled = serverNormalCeilingEnabled
            }
        case .committing:
            let settled: Bool
            switch committingMode {
            case .managed:
                settled = (serverMin == lMin && serverMax == lMax)
            case .normal:
                settled = (serverNormalMax == lNormalMax && serverNormalCeilingEnabled == lNormalCeilingEnabled)
            case nil:
                settled = true
            }
            if settled {
                commitTimeoutWorkItem?.cancel()
                commitTimeoutWorkItem = nil
                committingMode = nil
                if isReverting { isReverting = false }
                if statusPillError { statusPillError = false }
                if active != nil { active = nil }
                phase = .idle
            }
        case .dragging:
            break
        }
    }

    func handleDragChanged(
        locationX: CGFloat,
        startX: CGFloat,
        status: PowerStatus,
        optionHeld: Bool
    ) {
        serverMin = status.minBatteryPercent
        serverMax = status.maxBatteryPercent
        serverNormalMax = status.normalMaxBatteryPercent
        serverNormalCeilingEnabled = status.normalCeilingEnabled

        if phase != .dragging {
            commitTimeoutWorkItem?.cancel()
            commitTimeoutWorkItem = nil
            committingMode = nil
            isReverting = false
            statusPillError = false
            pushCursorIfNeeded()

            currentMode = status.controlMode
            dragMode = status.controlMode
            dragExpectedInstanceId = status.apiVersion >= 2 ? status.instanceId : nil
            dragExpectedStateRev = status.apiVersion >= 2 ? status.stateRev : nil
            dragStartX = startX
            lastDetent = nil
            wasAtClamp = false

            if status.controlMode == .normal {
                if phase == .idle {
                    lNormalMax = status.normalMaxBatteryPercent
                    lNormalCeilingEnabled = status.normalCeilingEnabled
                }
                let baseNorm = max(50, min(100, lNormalMax))
                let xNorm = Self.xForPercent(baseNorm)
                lNormalMax = baseNorm
                active = .normalMax
                awaitingMidpointDirection = false
                grab = abs(startX - xNorm) <= Self.hitHalfWidth ? (startX - xNorm) : 0
                phase = .dragging
            } else {
                if phase == .idle {
                    lMin = status.minBatteryPercent
                    lMax = status.maxBatteryPercent
                }

                let baseMin = max(Self.minFloor, min(80, lMin))
                let baseMax = max(Self.minCeiling, min(100, lMax))
                let xMin = Self.xForPercent(baseMin)
                let xMax = Self.xForPercent(baseMax)
                let dMin = abs(startX - xMin)
                let dMax = abs(startX - xMax)

                lMin = baseMin
                lMax = baseMax
                phase = .dragging

                if abs(dMin - dMax) < 1.0 {
                    let dx = locationX - startX
                    if abs(dx) < 1.0 {
                        active = nil
                        grab = 0
                        awaitingMidpointDirection = true
                        return
                    }
                    active = dx < 0 ? .min : .max
                    grab = 0
                    awaitingMidpointDirection = false
                } else {
                    let picked: RangeThumb = dMin < dMax ? .min : .max
                    active = picked
                    awaitingMidpointDirection = false
                    let thumbX = (picked == .min) ? xMin : xMax
                    grab = abs(startX - thumbX) <= Self.hitHalfWidth ? (startX - thumbX) : 0
                }
            }
        }

        if dragMode != status.controlMode {
            currentMode = status.controlMode
            cancelDrag()
            return
        }

        if awaitingMidpointDirection {
            let dx = locationX - dragStartX
            guard abs(dx) >= 1.0 else { return }
            active = dx < 0 ? .min : .max
            grab = 0
            awaitingMidpointDirection = false
        }

        guard let thumb = active else { return }

        let rawP = Int(round((locationX - grab - Self.innerInset) / Self.innerWidth * 100.0))
        var snappedP = rawP
        var detentHit: Int? = nil
        if !optionHeld {
            let nearest5 = Int(round(Double(rawP) / 5.0)) * 5
            if abs(rawP - nearest5) <= 1 {
                snappedP = nearest5
                detentHit = nearest5
            }
        }

        let lo: Int
        let hi: Int
        switch thumb {
        case .min:
            lo = Self.minFloor
            hi = max(Self.minFloor, min(80, lMax - 20))
        case .max:
            lo = min(100, max(Self.minCeiling, lMin + 20))
            hi = 100
        case .normalMax:
            lo = 50
            hi = 100
        }

        let clamped = max(lo, min(hi, snappedP))
        let atClamp = (snappedP <= lo || snappedP >= hi)

        if atClamp && !wasAtClamp {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        } else if let d = detentHit, d == clamped, d != lastDetent {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        wasAtClamp = atClamp
        lastDetent = (detentHit == clamped) ? clamped : nil

        switch thumb {
        case .min:
            if lMin != clamped { lMin = clamped }
        case .max:
            if lMax != clamped { lMax = clamped }
        case .normalMax:
            if lNormalMax != clamped { lNormalMax = clamped }
            let nextEnabled = clamped < 100
            if lNormalCeilingEnabled != nextEnabled { lNormalCeilingEnabled = nextEnabled }
        }
    }

    func handleDragEnded(vm: MonitorViewModel) {
        guard phase == .dragging else { return }
        if !hoveringBar { popCursorIfNeeded() }

        let draggedThumb = active
        let boundMode = dragMode
        let boundInst = dragExpectedInstanceId
        let boundRev = dragExpectedStateRev
        awaitingMidpointDirection = false
        grab = 0
        dragMode = nil
        dragExpectedInstanceId = nil
        dragExpectedStateRev = nil

        guard let mode = boundMode,
              let thumb = draggedThumb,
              mode == currentMode,
              let liveStatus = vm.currentStatusSnapshot,
              liveStatus.controlMode == mode else {
            cancelDrag()
            return
        }

        if let rev = boundRev, liveStatus.apiVersion >= 2, liveStatus.stateRev != rev {
            cancelDrag()
            return
        }

        switch mode {
        case .managed:
            guard thumb == .min || thumb == .max else {
                cancelDrag()
                return
            }
            normalizePair(priority: thumb)
            if lMin == serverMin && lMax == serverMax {
                active = nil
                phase = .idle
                return
            }
            commitManagedRange(
                minVal: lMin,
                maxVal: lMax,
                thumb: thumb,
                dragMode: mode,
                expectedInstanceId: boundInst,
                expectedStateRev: boundRev,
                vm: vm
            )
        case .normal:
            guard thumb == .normalMax else {
                cancelDrag()
                return
            }
            lNormalMax = max(50, min(100, lNormalMax))
            let nextEnabled = lNormalMax < 100
            lNormalCeilingEnabled = nextEnabled
            if lNormalMax == serverNormalMax && lNormalCeilingEnabled == serverNormalCeilingEnabled {
                active = nil
                phase = .idle
                return
            }
            commitNormalCeiling(
                maxVal: lNormalMax,
                enabled: nextEnabled,
                dragMode: mode,
                expectedInstanceId: boundInst,
                expectedStateRev: boundRev,
                vm: vm
            )
        }
    }

    func nudge(thumb: RangeThumb, delta: Int, status: PowerStatus, vm: MonitorViewModel) {
        serverMin = status.minBatteryPercent
        serverMax = status.maxBatteryPercent
        serverNormalMax = status.normalMaxBatteryPercent
        serverNormalCeilingEnabled = status.normalCeilingEnabled
        currentMode = status.controlMode
        commitTimeoutWorkItem?.cancel()
        commitTimeoutWorkItem = nil
        isReverting = false
        statusPillError = false

        let expInst = status.apiVersion >= 2 ? status.instanceId : nil
        let expRev = status.apiVersion >= 2 ? status.stateRev : nil

        switch thumb {
        case .normalMax:
            guard status.controlMode == .normal else { return }
            let cur = max(50, min(100, phase == .idle ? status.normalMaxBatteryPercent : lNormalMax))
            let raw = cur + delta
            let clamped = max(50, min(100, raw))
            if raw < 50 || raw > 100 {
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
            lNormalMax = clamped
            let nextEnabled = clamped < 100
            lNormalCeilingEnabled = nextEnabled
            guard lNormalMax != serverNormalMax || lNormalCeilingEnabled != serverNormalCeilingEnabled else {
                phase = .idle
                active = nil
                return
            }
            commitNormalCeiling(
                maxVal: lNormalMax,
                enabled: nextEnabled,
                dragMode: .normal,
                expectedInstanceId: expInst,
                expectedStateRev: expRev,
                vm: vm
            )

        case .min, .max:
            guard status.controlMode == .managed else { return }
            var nextMin = max(Self.minFloor, min(80, phase == .idle ? status.minBatteryPercent : lMin))
            var nextMax = max(Self.minCeiling, min(100, phase == .idle ? status.maxBatteryPercent : lMax))

            switch thumb {
            case .min:
                let hi = max(Self.minFloor, min(80, nextMax - 20))
                let raw = nextMin + delta
                let clamped = max(Self.minFloor, min(hi, raw))
                if raw < Self.minFloor || raw > hi {
                    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                }
                nextMin = clamped
            case .max:
                let lo = min(100, max(Self.minCeiling, nextMin + 20))
                let raw = nextMax + delta
                let clamped = max(lo, min(100, raw))
                if raw < lo || raw > 100 {
                    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                }
                nextMax = clamped
            case .normalMax:
                break
            }

            if nextMax - nextMin < 20 {
                if thumb == .min {
                    nextMin = max(Self.minFloor, nextMax - 20)
                } else {
                    nextMax = min(100, nextMin + 20)
                }
            }

            lMin = nextMin
            lMax = nextMax

            guard lMin != serverMin || lMax != serverMax else {
                phase = .idle
                active = nil
                return
            }
            commitManagedRange(
                minVal: lMin,
                maxVal: lMax,
                thumb: thumb,
                dragMode: .managed,
                expectedInstanceId: expInst,
                expectedStateRev: expRev,
                vm: vm
            )
        }
    }

    private func normalizePair(priority: RangeThumb) {
        lMin = max(Self.minFloor, min(80, lMin))
        lMax = max(Self.minCeiling, min(100, lMax))
        if lMax - lMin < 20 {
            if priority == .min {
                lMin = max(Self.minFloor, lMax - 20)
            } else {
                lMax = min(100, lMin + 20)
            }
        }
    }

    private func commitManagedRange(
        minVal: Int,
        maxVal: Int,
        thumb: RangeThumb?,
        dragMode: ControlMode,
        expectedInstanceId: String?,
        expectedStateRev: UInt64?,
        vm: MonitorViewModel
    ) {
        guard currentMode == dragMode else {
            cancelDrag()
            return
        }
        seq += 1
        let mySeq = seq
        committingMode = dragMode
        phase = .committing
        active = nil
        isReverting = false

        commitTimeoutWorkItem?.cancel()
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self = self,
                  self.seq == mySeq,
                  self.phase == .committing,
                  self.currentMode == dragMode else { return }
            self.revertOnError(thumb: thumb)
        }
        commitTimeoutWorkItem = timeoutItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: timeoutItem)

        vm.setRange(
            minPercent: minVal,
            maxPercent: maxVal,
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        ) { [weak self] ok, updated, _ in
            guard let self = self,
                  self.seq == mySeq,
                  self.currentMode == dragMode else { return }
            self.commitTimeoutWorkItem?.cancel()
            self.commitTimeoutWorkItem = nil
            self.committingMode = nil

            if ok {
                if let st = updated {
                    if st.controlMode != dragMode {
                        self.syncFromPoll(st)
                        return
                    }
                    self.serverMin = st.minBatteryPercent
                    self.serverMax = st.maxBatteryPercent
                    self.lMin = st.minBatteryPercent
                    self.lMax = st.maxBatteryPercent
                }
                self.isReverting = false
                self.statusPillError = false
                self.phase = .idle
            } else {
                self.revertOnError(thumb: thumb)
            }
        }
    }

    private func commitNormalCeiling(
        maxVal: Int,
        enabled: Bool,
        dragMode: ControlMode,
        expectedInstanceId: String?,
        expectedStateRev: UInt64?,
        vm: MonitorViewModel
    ) {
        guard currentMode == dragMode else {
            cancelDrag()
            return
        }
        seq += 1
        let mySeq = seq
        committingMode = dragMode
        phase = .committing
        active = nil
        isReverting = false

        commitTimeoutWorkItem?.cancel()
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self = self,
                  self.seq == mySeq,
                  self.phase == .committing,
                  self.currentMode == dragMode else { return }
            self.revertOnError(thumb: .normalMax)
        }
        commitTimeoutWorkItem = timeoutItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: timeoutItem)

        vm.setNormalCeiling(
            maxPercent: maxVal,
            enabled: enabled,
            expectedInstanceId: expectedInstanceId,
            expectedStateRev: expectedStateRev
        ) { [weak self] ok, updated, _ in
            guard let self = self,
                  self.seq == mySeq,
                  self.currentMode == dragMode else { return }
            self.commitTimeoutWorkItem?.cancel()
            self.commitTimeoutWorkItem = nil
            self.committingMode = nil

            if ok {
                if let st = updated {
                    if st.controlMode != dragMode {
                        self.syncFromPoll(st)
                        return
                    }
                    self.serverNormalMax = st.normalMaxBatteryPercent
                    self.serverNormalCeilingEnabled = st.normalCeilingEnabled
                    self.lNormalMax = st.normalMaxBatteryPercent
                    self.lNormalCeilingEnabled = st.normalCeilingEnabled
                }
                self.isReverting = false
                self.statusPillError = false
                self.phase = .idle
            } else {
                self.revertOnError(thumb: .normalMax)
            }
        }
    }

    private func revertOnError(thumb: RangeThumb?) {
        committingMode = nil
        isReverting = true
        lMin = serverMin
        lMax = serverMax
        lNormalMax = serverNormalMax
        lNormalCeilingEnabled = serverNormalCeilingEnabled
        phase = .idle
        active = nil

        errorFlashThumb = thumb ?? .max
        statusPillError = true

        flashClearWorkItem?.cancel()
        let flashItem = DispatchWorkItem { [weak self] in
            self?.errorFlashThumb = nil
            self?.isReverting = false
        }
        flashClearWorkItem = flashItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: flashItem)

        errorPillClearWorkItem?.cancel()
        let pillItem = DispatchWorkItem { [weak self] in
            self?.statusPillError = false
        }
        errorPillClearWorkItem = pillItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.20, execute: pillItem)
    }
}

struct BatteryRangeBarView: View {
    let status: PowerStatus
    @ObservedObject var vm: MonitorViewModel
    @ObservedObject var ui: PanelUIState
    @ObservedObject var rangeCtl: RangeCtl
    @ObservedObject var prefs: AppPreferences

    private let barTotalWidth: CGFloat = 276
    private let bodyWidth: CGFloat = RangeCtl.bodyWidth
    private let bodyHeight: CGFloat = 20
    private let zoneHeight: CGFloat = 26
    private let innerHeight: CGFloat = 15

    var body: some View {
        let theme = prefs.palette
        let lang = prefs.lang
        let isManaged = status.controlMode == .managed
        let displayMode = status.displayControlMode
        let isChargingFlow = status.physicalPowerFlow == .chargingOrHoldingAC
        let flowFg = isChargingFlow ? theme.green : theme.red
        let flowSoft = isChargingFlow ? theme.greenSoft : theme.redSoft
        let hasBattery = status.batteryPercent >= 0
        let pct = max(0, min(100, status.batteryPercent))
        let sMin = rangeCtl.shownMin(server: status.minBatteryPercent)
        let sMax = rangeCtl.shownMax(server: status.maxBatteryPercent)
        let sNormMax = rangeCtl.shownNormalMax(server: status.normalMaxBatteryPercent)
        let sNormEnabled = rangeCtl.shownNormalCeilingEnabled(server: status.normalCeilingEnabled)
        let reduceMotion = isReduceMotionEnabled

        let isPassthrough = status.chargeInhibitAvailable
            || (isManaged && rangeCtl.phase == .idle && status.ceilingMode == "passthrough")

        let showNormalCHIEHint = !isManaged
            && displayMode == .normalCeiling
            && !rangeCtl.statusPillError
            && sNormEnabled
            && sNormMax < 100
            && !status.chargeInhibitAvailable

        let (chipText, chipFg, chipBg): (String, Color, Color) = {
            if rangeCtl.statusPillError {
                return (L10n.t(lang, "保存失败", "Save Failed"), theme.red, theme.redSoft)
            }
            switch displayMode {
            case .managed:
                switch status.cyclePhase {
                case .recharging:
                    return (L10n.t(lang, "正在回充", "Recharging"), flowFg, flowSoft)
                case .discharging:
                    return (L10n.t(lang, "正在放电", "Discharging"), flowFg, flowSoft)
                case .holding:
                    if sMax >= 100 {
                        return (L10n.t(lang, "充满 100%", "Full 100%"), flowFg, flowSoft)
                    }
                    if isPassthrough {
                        return (L10n.t(lang, "外电直通", "AC Hold"), flowFg, flowSoft)
                    }
                    return (L10n.t(lang, "区间循环", "Range Cycle"), flowFg, flowSoft)
                case .idle:
                    return (L10n.t(lang, "区间循环", "Range Cycle"), flowFg, flowSoft)
                }
            case .normalCeiling:
                if status.chargeInhibitAvailable {
                    return (L10n.t(lang, "外电直通 \(sNormMax)%", "AC Hold \(sNormMax)%"), flowFg, flowSoft)
                }
                return (L10n.t(lang, "充电上限 \(sNormMax)%", "Limit \(sNormMax)%"), flowFg, flowSoft)
            case .full:
                return (L10n.t(lang, "充满 100%", "Full 100%"), flowFg, flowSoft)
            case .off:
                return (L10n.t(lang, "已停用", "Off"), theme.muted, theme.pill)
            }
        }()

        let readoutSuffix: String = {
            guard hasBattery else { return "" }
            let plugged = status.isPhysicallyPluggedInHint
            let mins = status.timeRemainingMinutes
            let timeStr: String? = (mins > 0 && mins < 1440)
                ? String(format: "%d:%02d", mins / 60, mins % 60)
                : nil

            if isManaged {
                switch status.cyclePhase {
                case .recharging:
                    if status.isCharging {
                        if let t = timeStr {
                            return L10n.t(lang, " · 充至 \(sMax)% 约\(t)", " · to \(sMax)% (~\(t))")
                        }
                        return L10n.t(lang, " · 充至 \(sMax)%", " · to \(sMax)%")
                    }
                    return plugged
                        ? L10n.t(lang, " · 待充至 \(sMax)%", " · Wait to \(sMax)%")
                        : L10n.t(lang, " · 未插电待充至 \(sMax)%", " · Unplugged · \(sMax)%")
                case .holding:
                    if sMax >= 100 {
                        if plugged { return L10n.t(lang, " · 充满后用外电", " · AC after full") }
                        if let t = timeStr { return L10n.t(lang, " · 剩余\(t)", " · \(t) left") }
                        return L10n.t(lang, " · 充满后用外电", " · AC after full")
                    }
                    if plugged {
                        return status.chargeInhibited
                            ? L10n.t(lang, " · 外电直通 \(sMax)%", " · AC Hold \(sMax)%")
                            : L10n.t(lang, " · 目标 \(sMax)%", " · Target \(sMax)%")
                    }
                    if let t = timeStr { return L10n.t(lang, " · 剩余\(t)", " · \(t) left") }
                    return L10n.t(lang, " · 目标 \(sMax)%", " · Target \(sMax)%")
                case .discharging:
                    if let t = timeStr { return L10n.t(lang, " · 剩余\(t)", " · \(t) left") }
                    if plugged && status.adapterBlocked {
                        return L10n.t(lang, " · 放电至 \(sMin)%", " · To \(sMin)%")
                    }
                    return ""
                case .idle:
                    break
                }
            } else if status.normalCeilingActive {
                if status.chargeInhibited {
                    return L10n.t(lang, " · 外电直通 \(sNormMax)%", " · AC Hold \(sNormMax)%")
                }
                if status.adapterBlocked {
                    return L10n.t(lang, " · 限充 \(max(0, sNormMax - 3))~\(sNormMax)%", " · Cap \(max(0, sNormMax - 3))–\(sNormMax)%")
                }
            }

            if status.isCharging {
                if !isManaged && sNormEnabled && sNormMax < 100 {
                    if let t = timeStr {
                        return L10n.t(lang, " · 充至 \(sNormMax)% 约\(t)", " · to \(sNormMax)% (~\(t))")
                    }
                    return L10n.t(lang, " · 充至 \(sNormMax)%", " · to \(sNormMax)%")
                }
                if let t = timeStr {
                    return L10n.t(lang, " · 充满 约\(t)", " · Full ~\(t)")
                }
                return ""
            } else {
                if let t = timeStr {
                    return L10n.t(lang, " · 剩余\(t)", " · \(t) left")
                }
                return ""
            }
        }()

        let fillColor: Color = {
            if vm.isLowPowerMode { return theme.batteryFillLowPower }
            return isChargingFlow ? theme.batteryFillGreen : theme.batteryFillRed
        }()

        let activeCeiling: Int = {
            if isManaged { return sMax }
            return (sNormEnabled && sNormMax < 100) ? sNormMax : 100
        }()

        let thumbAnim: Animation? = {
            if reduceMotion || rangeCtl.phase == .dragging { return nil }
            return .easeOut(duration: rangeCtl.isReverting ? 0.15 : 0.12)
        }()

        let xMin = RangeCtl.xForPercent(sMin)
        let xMax = RangeCtl.xForPercent(sMax)
        let xNorm = RangeCtl.xForPercent(sNormMax)
        let zoneLo = min(xMin, xMax)
        let zoneHi = max(xMin, xMax)
        let zoneW = max(0, zoneHi - zoneLo)

        let rightNotchAccent: Color = {
            if isManaged {
                if sMax >= 100 { return theme.batteryNotchNeutral }
                return flowFg
            } else {
                if displayMode == .off || !sNormEnabled || sNormMax >= 100 { return theme.batteryNotchNeutral }
                return flowFg
            }
        }()

        let modeSpring: Animation? = reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)
        let modeEase: Animation? = reduceMotion ? nil : .easeOut(duration: 0.22)
        let rightX: CGFloat = isManaged ? xMax : xNorm
        let rightAnim: Animation? = (rangeCtl.phase == .dragging) ? nil : modeSpring
        let isRightActive: Bool = isManaged ? (rangeCtl.active == .max) : (rangeCtl.phase == .dragging && rangeCtl.active == .normalMax)
        let isRightError: Bool = isManaged ? (rangeCtl.errorFlashThumb == .max) : (rangeCtl.errorFlashThumb == .normalMax)
        let isRightDimmed: Bool = !isManaged && (displayMode != .normalCeiling) && !isRightActive

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if hasBattery {
                    Text("\(pct)%")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundColor(theme.fg)
                    if !readoutSuffix.isEmpty {
                        Text(readoutSuffix)
                            .font(.system(size: 11, weight: .regular).monospacedDigit())
                            .foregroundColor(theme.muted)
                            .lineLimit(1)
                    }
                } else {
                    Text(L10n.t(lang, "无电池", "No Battery"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.muted)
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    let canToggleNormalCap = !isManaged
                        && !rangeCtl.statusPillError
                        && !status.pendingRestore
                        && (status.adapterControlAvailable || status.chargeInhibitAvailable)
                        && sNormMax < 100
                    let canForceDischargeNow = isManaged
                        && !rangeCtl.statusPillError
                        && (status.cyclePhase == .recharging || status.cyclePhase == .holding)
                        && !status.pendingRestore
                        && hasBattery
                        && pct > sMin
                        && status.adapterControlAvailable
                    let canForceRechargeNow = isManaged
                        && !rangeCtl.statusPillError
                        && status.cyclePhase == .discharging
                        && !status.pendingRestore
                        && hasBattery
                        && pct < sMax

                    if canToggleNormalCap {
                        SurfaceButton(
                            id: "bar-toggle-normal-cap",
                            ui: ui,
                            cornerRadius: 9,
                            normalFill: chipBg,
                            hoverFill: theme.pillHover,
                            border: theme.subtleBorder,
                            hoverBorder: theme.subtleHoverBorder,
                            pressScale: 0.96,
                            disabled: vm.isBusy,
                            action: {
                                rangeCtl.cancelDrag()
                                ui.clearPendingConfirm()
                                vm.setNormalCeilingEnabled(!status.normalCeilingEnabled)
                            }
                        ) {
                            Text(chipText)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundColor(chipFg)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .frame(height: 18)
                        }
                        .help(status.normalCeilingEnabled
                            ? L10n.t(lang, "点击切换为充满 100%", "Click to switch to Full 100%")
                            : L10n.t(lang, "点击恢复 \(sNormMax)% 充电上限", "Click to re-enable \(sNormMax)% limit"))
                        .transition(.opacity)
                    } else if canForceDischargeNow {
                        SurfaceButton(
                            id: "bar-force-discharge",
                            ui: ui,
                            cornerRadius: 9,
                            normalFill: theme.redSoft.opacity(0.85),
                            hoverFill: theme.redSoft,
                            border: theme.red.opacity(0.32),
                            hoverBorder: theme.red.opacity(0.62),
                            pressScale: 0.96,
                            disabled: vm.isBusy,
                            action: {
                                rangeCtl.cancelDrag()
                                if prefs.isConfirmDismissed(.dischargeNow) {
                                    ui.clearPendingConfirm()
                                    vm.forceDischarge()
                                } else {
                                    ui.requestConfirm(.dischargeNow)
                                }
                            }
                        ) {
                            HStack(spacing: 3) {
                                Image(systemName: "bolt.slash.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(L10n.t(lang, "立即放电", "Discharge Now"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(theme.red)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                        }
                        .help(L10n.t(lang, "跳过当前阶段，立即阻断外电并放电", "Skip current phase and block AC to discharge now"))
                        .transition(.opacity)
                    } else if canForceRechargeNow {
                        SurfaceButton(
                            id: "bar-force-recharge",
                            ui: ui,
                            cornerRadius: 9,
                            normalFill: theme.greenSoft.opacity(0.85),
                            hoverFill: theme.greenSoft,
                            border: theme.green.opacity(0.32),
                            hoverBorder: theme.green.opacity(0.62),
                            pressScale: 0.96,
                            disabled: vm.isBusy,
                            action: {
                                rangeCtl.cancelDrag()
                                ui.clearPendingConfirm()
                                vm.forceRecharge()
                            }
                        ) {
                            HStack(spacing: 3) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(L10n.t(lang, "立即回充", "Recharge Now"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(theme.green)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                        }
                        .help(L10n.t(lang, "暂停当前放电，立即回充至 \(sMax)% 后继续循环", "Pause blocking and recharge to \(sMax)%, then resume cycling"))
                        .transition(.opacity)
                    } else {
                        Text(chipText)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundColor(chipFg)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(chipBg)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .transition(.opacity)
                    }

                    if showNormalCHIEHint {
                        InfoHintIcon(
                            id: "hint-normal-chie-cap",
                            text: L10n.t(
                                lang,
                                "本机无独立停充键，达到上限时通过短时阻断外电维持在 [上限-3%, 上限]；点击左侧标签可切换为充满 100%，或拖至 100% 放开",
                                "This Mac lacks a dedicated charge-inhibit key, so the limit is held within [limit-3%, limit] via brief AC blocking. Click the badge to switch to Full 100%, or drag the slider to 100%."
                            ),
                            theme: theme,
                            ui: ui
                        )
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: isManaged)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: status.normalCeilingEnabled)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: status.cyclePhase)
            }
            .frame(height: 18)

            Spacer().frame(height: 5)

            ZStack(alignment: .leading) {
                HStack(spacing: 1.5) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.batteryTrough)
                        .frame(width: bodyWidth, height: bodyHeight)
                    RoundedRectangle(cornerRadius: 1.75, style: .continuous)
                        .fill(theme.batteryNub)
                        .frame(width: 3.5, height: 9)
                }

                if hasBattery && pct > 0 {
                    levelFillView(pct: pct, activeCeiling: activeCeiling, color: fillColor)
                        .offset(x: RangeCtl.innerInset)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.30), value: pct)
                        .animation(modeEase, value: activeCeiling)
                        .animation(modeEase, value: fillColor)
                }

                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(theme.batteryShellStroke, lineWidth: 1)
                    .frame(width: bodyWidth, height: bodyHeight)

                VStack(spacing: 0) {
                    Capsule()
                        .fill(theme.accent.opacity(theme.isDark ? 0.75 : 0.82))
                        .frame(width: max(0, zoneW), height: 1.5)
                    Spacer(minLength: 0)
                    Capsule()
                        .fill(theme.accent.opacity(theme.isDark ? 0.75 : 0.82))
                        .frame(width: max(0, zoneW), height: 1.5)
                }
                .frame(width: max(0, zoneW), height: bodyHeight)
                .offset(x: zoneLo)
                .opacity((isManaged && zoneW > 0) ? 1.0 : 0.0)
                .allowsHitTesting(false)
                .animation(thumbAnim, value: sMin)
                .animation(thumbAnim, value: sMax)
                .animation(modeEase, value: isManaged)

                thumbVisual(
                    fill: rangeCtl.errorFlashThumb == .min ? theme.red : theme.batteryCapsuleFill,
                    stroke: theme.batteryCapsuleStroke,
                    notchColor: theme.batteryNotchNeutral,
                    shadowColor: (isManaged && rangeCtl.active == .min) ? theme.batteryCapsuleShadowActive : theme.batteryCapsuleShadowIdle,
                    isActive: isManaged && rangeCtl.active == .min,
                    isDimmed: false,
                    reduceMotion: reduceMotion
                )
                .position(x: xMin, y: zoneHeight / 2.0)
                .opacity(isManaged ? 1.0 : 0.0)
                .scaleEffect((isManaged || reduceMotion) ? 1.0 : 0.70)
                .animation(thumbAnim, value: sMin)
                .animation(modeSpring, value: isManaged)

                thumbVisual(
                    fill: isRightError ? theme.red : theme.batteryCapsuleFill,
                    stroke: theme.batteryCapsuleStroke,
                    notchColor: rightNotchAccent,
                    shadowColor: isRightActive ? theme.batteryCapsuleShadowActive : theme.batteryCapsuleShadowIdle,
                    isActive: isRightActive,
                    isDimmed: isRightDimmed,
                    reduceMotion: reduceMotion
                )
                .position(x: rightX, y: zoneHeight / 2.0)
                .opacity((displayMode == .off && !isRightActive) ? 0.55 : 1.0)
                .animation(rightAnim, value: rightX)
                .animation(modeEase, value: isRightDimmed)
                .animation(modeEase, value: isManaged)

                if isManaged {
                    thumbAccessibilityTarget(
                        thumb: .min,
                        label: L10n.t(lang, "循环下限 \(sMin)%", "Cycle Floor \(sMin)%"),
                        valueText: "\(sMin)%",
                        x: xMin,
                        theme: theme
                    )
                    thumbAccessibilityTarget(
                        thumb: .max,
                        label: L10n.t(lang, "循环上限 \(sMax)%", "Cycle Ceiling \(sMax)%"),
                        valueText: "\(sMax)%",
                        x: xMax,
                        theme: theme
                    )
                } else {
                    thumbAccessibilityTarget(
                        thumb: .normalMax,
                        label: L10n.t(lang, "充电上限 \(sNormMax)%", "Charge Limit \(sNormMax)%"),
                        valueText: sNormEnabled ? "\(sNormMax)%" : L10n.t(lang, "充满 100%", "Full 100%"),
                        x: xNorm,
                        theme: theme
                    )
                }
            }
            .frame(width: barTotalWidth, height: zoneHeight, alignment: .leading)
            .contentShape(Rectangle())
            .coordinateSpace(name: "bar")
            .onHover { hovering in
                rangeCtl.setHoveringBar(hovering)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("bar"))
                    .onChanged { value in
                        rangeCtl.handleDragChanged(
                            locationX: value.location.x,
                            startX: value.startLocation.x,
                            status: status,
                            optionHeld: NSEvent.modifierFlags.contains(.option)
                        )
                    }
                    .onEnded { _ in
                        rangeCtl.handleDragEnded(vm: vm)
                    }
            )

            rowCLabelsUnified(
                isManaged: isManaged,
                sMin: sMin,
                sMax: sMax,
                sNormMax: sNormMax,
                sNormEnabled: sNormEnabled,
                xMin: xMin,
                xMax: xMax,
                xNorm: xNorm,
                thumbAnim: thumbAnim,
                modeSpring: modeSpring,
                modeEase: modeEase,
                reduceMotion: reduceMotion,
                theme: theme,
                lang: lang
            )
        }
        .frame(width: barTotalWidth)
    }

    private func levelFillView(pct: Int, activeCeiling: Int, color: Color) -> some View {
        let totalW = max(3.5, (CGFloat(pct) / 100.0) * RangeCtl.innerWidth)
        let clampedCeil = max(0, min(100, activeCeiling))
        let ceilW = min(totalW, (CGFloat(clampedCeil) / 100.0) * RangeCtl.innerWidth)
        let overW = max(0, totalW - ceilW)
        return HStack(spacing: 0) {
            Rectangle()
                .fill(color)
                .frame(width: max(0, ceilW), height: innerHeight)
            Rectangle()
                .fill(color.opacity(0.58))
                .frame(width: overW, height: innerHeight)
        }
        .frame(width: totalW, height: innerHeight)
        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
    }

    private func thumbVisual(
        fill: Color,
        stroke: Color,
        notchColor: Color,
        shadowColor: Color,
        isActive: Bool,
        isDimmed: Bool,
        reduceMotion: Bool
    ) -> some View {
        let w: CGFloat = isActive ? 6.5 : 5.5
        return ZStack {
            RoundedRectangle(cornerRadius: w / 2.0, style: .continuous)
                .fill(fill)
                .overlay(
                    RoundedRectangle(cornerRadius: w / 2.0, style: .continuous)
                        .stroke(stroke, lineWidth: 0.75)
                )
                .frame(width: w, height: 22)
                .shadow(color: shadowColor, radius: isActive ? 3.0 : 2.0, x: 0, y: 0.5)
            RoundedRectangle(cornerRadius: 0.6, style: .continuous)
                .fill(notchColor)
                .frame(width: 1.2, height: 8)
        }
        .opacity(isDimmed ? 0.38 : 1.0)
        .scaleEffect((isActive && !reduceMotion) ? 1.06 : 1.0)
        .frame(width: 10, height: zoneHeight)
        .allowsHitTesting(false)
    }

    private func thumbAccessibilityTarget(
        thumb: RangeThumb,
        label: String,
        valueText: String,
        x: CGFloat,
        theme: ThemePalette
    ) -> some View {
        theme.hitGhost
            .frame(width: 24, height: zoneHeight)
            .position(x: max(12, min(barTotalWidth - 12, x)), y: zoneHeight / 2.0)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(valueText)
            .accessibilityAdjustableAction { direction in
                let step = NSEvent.modifierFlags.contains(.shift) ? 5 : 1
                switch direction {
                case .increment:
                    rangeCtl.nudge(thumb: thumb, delta: step, status: status, vm: vm)
                case .decrement:
                    rangeCtl.nudge(thumb: thumb, delta: -step, status: status, vm: vm)
                @unknown default:
                    break
                }
            }
    }

    private func rowCLabelsUnified(
        isManaged: Bool,
        sMin: Int,
        sMax: Int,
        sNormMax: Int,
        sNormEnabled: Bool,
        xMin: CGFloat,
        xMax: CGFloat,
        xNorm: CGFloat,
        thumbAnim: Animation?,
        modeSpring: Animation?,
        modeEase: Animation?,
        reduceMotion: Bool,
        theme: ThemePalette,
        lang: ResolvedLanguage
    ) -> some View {
        let clampedMinX = max(14, min(barTotalWidth - 44, xMin))
        let clampedMaxX = max(clampedMinX + 28, min(barTotalWidth - 14, xMax))
        let clampedNormX = max(16, min(barTotalWidth - 16, xNorm))
        let rightLabelX = isManaged ? clampedMaxX : clampedNormX
        let rightLabelText = isManaged ? "\(sMax)%" : "\(sNormMax)%"
        let rightLabelColor = (isManaged || sNormEnabled) ? theme.muted : theme.faint.opacity(0.65)
        let rightLabelAnim: Animation? = (rangeCtl.phase == .dragging) ? nil : modeSpring

        return ZStack(alignment: .leading) {
            if isManaged, rangeCtl.phase == .dragging, let active = rangeCtl.active, active == .min || active == .max {
                let gap = max(0, sMax - sMin)
                let badgeText = active == .min
                    ? L10n.t(lang, "下限 \(sMin)% · 间隔 \(gap)%", "Min \(sMin)% · Gap \(gap)%")
                    : L10n.t(lang, "上限 \(sMax)% · 间隔 \(gap)%", "Max \(sMax)% · Gap \(gap)%")
                let activeX = active == .min ? xMin : xMax
                let badgeHalf: CGFloat = 62
                let badgeCenterX = max(badgeHalf, min(barTotalWidth - badgeHalf, activeX))

                let otherX = active == .min ? clampedMaxX : clampedMinX
                let otherLabel = active == .min ? "\(sMax)%" : "\(sMin)%"
                if abs(otherX - badgeCenterX) > badgeHalf + 18 {
                    Text(otherLabel)
                        .font(.system(size: 10, weight: .regular).monospacedDigit())
                        .foregroundColor(theme.muted.opacity(0.7))
                        .position(x: otherX, y: 8)
                }

                Text(badgeText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(theme.fg)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(height: 16)
                    .background(theme.pill)
                    .clipShape(Capsule())
                    .position(x: badgeCenterX, y: 8)
            } else if !isManaged, rangeCtl.phase == .dragging && rangeCtl.active == .normalMax {
                let badgeText = sNormMax >= 100
                    ? L10n.t(lang, "充满 100%", "Full 100%")
                    : L10n.t(lang, "充电上限 \(sNormMax)%", "Limit \(sNormMax)%")
                let badgeHalf: CGFloat = 48
                let badgeCenterX = max(badgeHalf, min(barTotalWidth - badgeHalf, xNorm))

                Text(badgeText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(theme.fg)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(height: 16)
                    .background(theme.pill)
                    .clipShape(Capsule())
                    .position(x: badgeCenterX, y: 8)
            } else {
                Text("\(sMin)%")
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundColor(theme.muted)
                    .frame(width: 28, alignment: .center)
                    .position(x: clampedMinX, y: 8)
                    .opacity(isManaged ? 1.0 : 0.0)
                    .scaleEffect((isManaged || reduceMotion) ? 1.0 : 0.85)
                    .animation(thumbAnim, value: sMin)
                    .animation(modeEase, value: isManaged)

                Text(rightLabelText)
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundColor(rightLabelColor)
                    .frame(width: 32, alignment: .center)
                    .position(x: rightLabelX, y: 8)
                    .animation(rightLabelAnim, value: rightLabelX)
                    .animation(modeEase, value: rightLabelColor)
            }
        }
        .frame(width: barTotalWidth, height: 16)
    }
}
