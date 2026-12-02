import AppKit
import Foundation
import IPCProtocol
import QuartzCore
import SwiftUI

@available(macOS 14.0, *)
private final class DisplayLinkDriver: NSObject {
    private var link: CADisplayLink?
    private var onTick: (() -> Void)?

    func start(window: NSWindow, onTick: @escaping () -> Void) {
        stop()
        self.onTick = onTick
        let dl = window.displayLink(target: self, selector: #selector(handleTick(_:)))
        dl.add(to: .main, forMode: .common)
        self.link = dl
    }

    @objc private func handleTick(_ sender: CADisplayLink) {
        onTick?()
    }

    func stop() {
        link?.invalidate()
        link = nil
        onTick = nil
    }

    deinit {
        stop()
    }
}

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class MenuBarController: NSObject {
    private let panelWidth: CGFloat = PowerPanelView.defaultWidth
    private let statusItem: NSStatusItem
    private let prefs = AppPreferences()
    private let vm: MonitorViewModel
    private let ui = PanelUIState()
    private let rangeCtl = RangeCtl()

    // Lazily instantiated on first click so unopened cold RSS stays minimal.
    private var hosting: NSHostingController<PowerPanelView>?
    private var panel: FloatingPanel?

    private var targetHeight: CGFloat = 460
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    private var lastResignCloseTime: CFTimeInterval = 0
    private var openGraceDeadline: CFTimeInterval = 0
    private var lastOpenShowingSettings: Bool = false

    private var lastDisplayedBarWatts: Int?
    private var lastTitleRenderKey: String = ""
    private var lastToolTip: String = ""

    private var displayLinkBox: AnyObject?
    private var fallbackTimer: Timer?
    private var animStartTime: CFTimeInterval = 0
    private var animDuration: CFTimeInterval = 0.22
    private var lastShadowInvalidateTime: CFTimeInterval = 0
    private var animStartHeight: CGFloat = 460
    private var animEndHeight: CGFloat = 460
    private var animAnchorX: CGFloat = 0
    private var animAnchorTopY: CGFloat = 0
    private var animAnchorMinY: CGFloat = 0

    override init() {
        let vm = MonitorViewModel(prefs: prefs)
        self.vm = vm
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        prefs.onAppearanceChanged = { [weak self] mode in
            guard let self = self else { return }
            self.panel?.appearance = mode.nsAppearance
            self.prefs.refreshSystemAppearance()
            if self.panel?.isVisible == true {
                self.panel?.invalidateShadow()
            }
        }
        prefs.onLanguageChanged = { [weak self] _ in
            guard let self = self else { return }
            self.lastTitleRenderKey = ""
            self.lastToolTip = ""
            self.applyBarStyle(status: self.vm.currentStatusSnapshot)
        }

        if let button = statusItem.button {
            button.image = nil
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        vm.onBarStatusUpdated = { [weak self] st in
            guard let self = self else { return }
            self.applyBarStyle(status: st)
            if self.vm.isPanelVisible, let st = st {
                self.rangeCtl.syncFromPoll(st)
            }
        }
        ui.onTargetHeightChanged = { [weak self] h in
            self?.handleTargetHeightChange(h)
        }

        applyBarStyle(status: nil)
    }

    deinit {
        shutdown()
    }

    func shutdown() {
        closePanel()
        if let obs = resignKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            resignKeyObserver = nil
        }
        vm.stop()
        ui.cleanup()
        rangeCtl.cleanup()
        prefs.cleanup()
    }

    private func ensurePanelCreated() -> (panel: FloatingPanel, hosting: NSHostingController<PowerPanelView>) {
        if let existingPanel = panel, let existingHosting = hosting {
            return (existingPanel, existingHosting)
        }

        if let iconPath = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
           let iconImg = NSImage(contentsOfFile: iconPath) {
            NSApp.applicationIconImage = iconImg
        }

        let newHosting = NSHostingController(rootView: PowerPanelView(vm: vm, ui: ui, rangeCtl: rangeCtl, prefs: prefs))
        if #available(macOS 13.0, *) {
            newHosting.sizingOptions = []
        }
        newHosting.view.wantsLayer = true
        newHosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        newHosting.view.autoresizingMask = [.width, .height]

        let newPanel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: targetHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.contentViewController = newHosting
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.level = .statusBar
        newPanel.hidesOnDeactivate = false
        newPanel.isMovableByWindowBackground = false
        newPanel.appearance = prefs.appearance.nsAppearance
        newPanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]

        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: newPanel,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, let p = self.panel else { return }
            if p.isVisible {
                if self.isMouseInsideStatusButton() {
                    self.lastResignCloseTime = CACurrentMediaTime()
                }
                self.closePanel()
            }
        }

        self.hosting = newHosting
        self.panel = newPanel
        return (newPanel, newHosting)
    }

    private func isMouseInsideStatusButton() -> Bool {
        guard let button = statusItem.button, let btnWin = button.window else { return false }
        let btnRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
        return btnRect.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
    }

    @objc private func togglePanel(_ sender: AnyObject?) {
        if panel?.isVisible == true {
            closePanel()
        } else if CACurrentMediaTime() - lastResignCloseTime < 0.45 {
            lastResignCloseTime = 0
        } else {
            openPanel()
        }
    }

    private func computeAnchorAndClamp(
        desiredHeight: CGFloat
    ) -> (x: CGFloat, topY: CGFloat, clampedHeight: CGFloat, minY: CGFloat)? {
        guard let button = statusItem.button, let btnWin = button.window else { return nil }
        let screen = btnWin.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let btnScreenRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
        let topY = round(min(btnScreenRect.minY - 6, visible.maxY - 6))
        let minY = round(visible.minY + 12)
        let availableHeight = max(180, topY - minY)
        let clampedH = round(min(max(desiredHeight, 150), availableHeight))

        let availBody = max(100, floor(availableHeight - ui.headerHeight - ui.footerHeight))
        ui.updateAvailableBodyHeight(availBody)

        let idealX = btnScreenRect.midX - panelWidth / 2.0
        let clampedX = round(max(visible.minX + 8, min(idealX, visible.maxX - panelWidth - 8)))
        return (clampedX, topY, clampedH, minY)
    }

    private func handleTargetHeightChange(_ newHeight: CGFloat) {
        let rounded = ceil(newHeight)
        guard abs(rounded - targetHeight) >= 1.0 else { return }
        targetHeight = rounded
        guard let panel = panel else { return }
        if panel.isVisible {
            if CACurrentMediaTime() < openGraceDeadline && ui.showingSettings == lastOpenShowingSettings {
                snapPanelToHeight(rounded)
            } else {
                openGraceDeadline = 0
                animatePanelToHeight(rounded)
            }
        } else {
            snapPanelToHeight(rounded)
        }
    }

    private func snapPanelToHeight(_ height: CGFloat) {
        stopHeightAnimation()
        guard let panel = panel, let anchor = computeAnchorAndClamp(desiredHeight: height) else { return }
        let maxH = max(150, anchor.topY - anchor.minY)
        let clampedH = min(anchor.clampedHeight, maxH)
        let originY = round(max(anchor.minY, anchor.topY - clampedH))
        let frame = NSRect(x: anchor.x, y: originY, width: panelWidth, height: clampedH)
        if panel.frame != frame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(frame, display: true)
            CATransaction.commit()
            panel.invalidateShadow()
        }
    }

    private func animatePanelToHeight(_ height: CGFloat) {
        guard let panel = panel, let anchor = computeAnchorAndClamp(desiredHeight: height) else { return }
        let startH = panel.frame.height
        let endH = anchor.clampedHeight
        if isReduceMotionEnabled || abs(endH - startH) < 1.0 || abs(panel.frame.origin.x - anchor.x) >= 1.0 {
            snapPanelToHeight(endH)
            return
        }

        stopHeightAnimation()
        let now = CACurrentMediaTime()
        animStartTime = now
        lastShadowInvalidateTime = now
        animDuration = 0.22
        animStartHeight = startH
        animEndHeight = endH
        animAnchorX = anchor.x
        animAnchorTopY = anchor.topY
        animAnchorMinY = anchor.minY

        if #available(macOS 14.0, *) {
            let driver = DisplayLinkDriver()
            driver.start(window: panel) { [weak self] in
                self?.advanceHeightFrame()
            }
            displayLinkBox = driver
        } else {
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.advanceHeightFrame()
            }
            RunLoop.main.add(t, forMode: .common)
            fallbackTimer = t
        }
    }

    private func advanceHeightFrame() {
        guard let panel = panel else {
            stopHeightAnimation()
            return
        }
        let now = CACurrentMediaTime()
        let elapsed = now - animStartTime
        let rawT = min(1.0, max(0.0, elapsed / animDuration))
        let inv = 1.0 - rawT
        let eased = 1.0 - inv * inv * inv * inv

        let maxH = max(150, animAnchorTopY - animAnchorMinY)
        let curH = animStartHeight + (animEndHeight - animStartHeight) * CGFloat(eased)
        let snappedH = min(maxH, round(curH * 2.0) / 2.0)
        let originY = max(animAnchorMinY, animAnchorTopY - snappedH)
        let frame = NSRect(x: animAnchorX, y: originY, width: panelWidth, height: snappedH)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if rawT >= 1.0 {
            let finalH = min(maxH, animEndHeight)
            let finalOriginY = max(animAnchorMinY, animAnchorTopY - finalH)
            let finalFrame = NSRect(x: animAnchorX, y: finalOriginY, width: panelWidth, height: finalH)
            panel.setFrame(finalFrame, display: true)
            CATransaction.commit()
            panel.invalidateShadow()
            stopHeightAnimation()
        } else {
            panel.setFrame(frame, display: false)
            CATransaction.commit()
            if now - lastShadowInvalidateTime >= 0.032 {
                lastShadowInvalidateTime = now
                panel.invalidateShadow()
            }
        }
    }

    private func stopHeightAnimation() {
        if #available(macOS 14.0, *), let driver = displayLinkBox as? DisplayLinkDriver {
            driver.stop()
        }
        displayLinkBox = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    private func computeFreshContentHeight(hosting: NSHostingController<PowerPanelView>) -> CGFloat {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hosting.view.needsLayout = true
        hosting.view.layoutSubtreeIfNeeded()
        CATransaction.commit()
        CATransaction.flush()
        hosting.view.layoutSubtreeIfNeeded()
        return ui.targetPanelHeight
    }

    private func openPanel() {
        let (panel, hosting) = ensurePanelCreated()
        ui.clearTransientState()
        vm.setPanelVisible(true)
        if let st = vm.status {
            rangeCtl.syncFromPoll(st)
        }
        targetHeight = computeFreshContentHeight(hosting: hosting)
        snapPanelToHeight(targetHeight)
        lastOpenShowingSettings = ui.showingSettings
        openGraceDeadline = CACurrentMediaTime() + 0.08

        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        panel.makeFirstResponder(nil)
        if isReduceMotionEnabled {
            panel.alphaValue = 1.0
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.alphaValue = 0.0
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        }
        panel.makeFirstResponder(nil)

        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                guard let self = self, let p = self.panel else { return }
                if p.isVisible {
                    if self.isMouseInsideStatusButton() {
                        self.lastResignCloseTime = CACurrentMediaTime()
                    }
                    self.closePanel()
                }
            }
        }
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let modifiers = event.modifierFlags.intersection([.command, .control, .option])
                if event.keyCode == 53, modifiers.isEmpty, self?.panel?.isVisible == true {
                    if self?.rangeCtl.phase == .dragging {
                        self?.rangeCtl.cancelDrag(suppressGesture: true)
                    } else if self?.ui.pendingConfirm != nil {
                        self?.ui.clearPendingConfirm()
                    } else if self?.ui.showingSettings == true {
                        self?.ui.toggleSettings(false)
                    } else {
                        self?.closePanel()
                    }
                    return nil
                }
                return event
            }
        }
    }

    private func closePanel() {
        vm.setPanelVisible(false)
        openGraceDeadline = 0
        stopHeightAnimation()
        rangeCtl.cancelDrag()
        ui.clearTransientState()
        ui.showingSettings = false
        panel?.orderOut(nil)
        panel?.alphaValue = 1.0
        if let mon = globalClickMonitor {
            NSEvent.removeMonitor(mon)
            globalClickMonitor = nil
        }
        if let mon = localKeyMonitor {
            NSEvent.removeMonitor(mon)
            localKeyMonitor = nil
        }
    }

    private func stabilizedIntegerWatts(_ rawWatts: Double) -> Int {
        if abs(rawWatts) < 0.05 {
            lastDisplayedBarWatts = 0
            return 0
        }
        if let prev = lastDisplayedBarWatts {
            // 0.35W hysteresis deadband around the +/-0.5W integer boundary prevents +/-0.2W SMC noise flips.
            if abs(rawWatts - Double(prev)) < 0.85 {
                return prev
            }
        }
        let rounded = Int(rawWatts.rounded())
        lastDisplayedBarWatts = rounded
        return rounded
    }

    private func applyBarStyle(status: PowerStatus?) {
        guard let button = statusItem.button else { return }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        let lang = prefs.lang
        let theme = prefs.palette

        guard let st = status else {
            lastDisplayedBarWatts = nil
            let titleKey = "offline|\(lang.rawValue)"
            if lastTitleRenderKey != titleKey {
                lastTitleRenderKey = titleKey
                button.attributedTitle = NSAttributedString(
                    string: "--W",
                    attributes: [.font: font, .foregroundColor: NSColor.systemOrange]
                )
            }
            let offlineTip = L10n.t(lang, "MacDischarge：后台服务未运行", "MacDischarge: Daemon not running")
            if lastToolTip != offlineTip {
                lastToolTip = offlineTip
                button.toolTip = offlineTip
            }
            return
        }

        let w = stabilizedIntegerWatts(st.batteryWatts)
        let barTitle: String
        if w < 0 {
            barTitle = "\(w)W"
        } else if w > 0 {
            barTitle = "+\(w)W"
        } else {
            barTitle = "0W"
        }

        let color: NSColor
        let colorTag: String
        if st.pendingRestore || st.batteryPercent < 0 {
            color = .systemOrange
            colorTag = "o"
        } else if w < 0 {
            color = .systemRed
            colorTag = "r"
        } else if w > 0 {
            color = .systemGreen
            colorTag = "g"
        } else {
            color = .labelColor
            colorTag = "n"
        }

        let titleRenderKey = "\(barTitle)|\(colorTag)|\(lang.rawValue)"
        if lastTitleRenderKey != titleRenderKey {
            lastTitleRenderKey = titleRenderKey
            button.attributedTitle = NSAttributedString(
                string: barTitle,
                attributes: [.font: font, .foregroundColor: color]
            )
        }

        let pluggedIn = st.isPhysicallyPluggedInHint
        let plugSummary: String
        if pluggedIn {
            let proto = st.adapterProtocol.isEmpty
                ? L10n.t(lang, "已接电源", "Connected")
                : L10n.adapterProtocol(st.adapterProtocol, lang: lang)
            plugSummary = st.adapterRatedWatts > 0 ? "\(proto)(\(st.adapterRatedWatts)W)" : proto
        } else {
            plugSummary = L10n.t(lang, "未接电源", "Unplugged")
        }
        let flowSummary: String
        if w < 0 {
            flowSummary = L10n.t(lang, "放电 \(w)W", "Drain \(w)W")
        } else if w > 0 {
            flowSummary = L10n.t(lang, "充电 +\(w)W", "Charge +\(w)W")
        } else {
            flowSummary = "0W"
        }
        let modeSummary: String = {
            switch st.displayControlMode {
            case .managed: return L10n.t(lang, "区间循环", "Range Cycle")
            case .normalCeiling: return L10n.t(lang, "充电上限", "Charge Limit")
            case .full: return L10n.t(lang, "充满 100%", "Full 100%")
            case .off: return L10n.t(lang, "已停用", "Off")
            }
        }()
        let stateSummary = resolveStatusBadge(st, theme: theme, lang: lang).label
        let tip = "MacDischarge · \(modeSummary) · \(plugSummary) · \(stateSummary) · \(flowSummary)"
        if lastToolTip != tip {
            lastToolTip = tip
            button.toolTip = tip
        }
    }
}
