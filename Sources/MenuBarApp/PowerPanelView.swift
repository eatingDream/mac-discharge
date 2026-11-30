import IPCProtocol
import SwiftUI

struct StatusDisplayBadge {
    let label: String
    let color: Color
    let softBg: Color
    let displayMode: DisplayControlMode
    let isPulsing: Bool
    let isOfflineOrPending: Bool
}

func resolveStatusBadge(_ status: PowerStatus?, theme: ThemePalette, lang: ResolvedLanguage) -> StatusDisplayBadge {
    guard let st = status else {
        return StatusDisplayBadge(
            label: L10n.t(lang, "未连接", "Offline"),
            color: theme.amber,
            softBg: theme.amberSoft,
            displayMode: .off,
            isPulsing: false,
            isOfflineOrPending: true
        )
    }
    if st.pendingRestore {
        return StatusDisplayBadge(
            label: L10n.t(lang, "恢复供电中", "Restoring AC"),
            color: theme.amber,
            softBg: theme.amberSoft,
            displayMode: st.displayControlMode,
            isPulsing: false,
            isOfflineOrPending: true
        )
    }
    if st.batteryPercent < 0 {
        return StatusDisplayBadge(
            label: L10n.t(lang, "电量待确认", "Battery Unknown"),
            color: theme.amber,
            softBg: theme.amberSoft,
            displayMode: st.displayControlMode,
            isPulsing: false,
            isOfflineOrPending: true
        )
    }

    let plugged = st.isPhysicallyPluggedInHint
    let isChargingFlow = st.physicalPowerFlow == .chargingOrHoldingAC
    let flowColor = isChargingFlow ? theme.green : theme.red
    let flowSoftBg = isChargingFlow ? theme.greenSoft : theme.redSoft
    let mode = st.displayControlMode

    switch mode {
    case .off:
        return StatusDisplayBadge(
            label: L10n.t(lang, "已停用", "Off"),
            color: theme.muted,
            softBg: theme.pill,
            displayMode: .off,
            isPulsing: false,
            isOfflineOrPending: false
        )

    case .full:
        let label: String
        if plugged {
            if st.isEffectivelyCharging {
                label = L10n.t(lang, "充满 100% · 充电中", "Full 100% · Charging")
            } else if st.batteryPercent >= 100 {
                label = L10n.t(lang, "已充满 100%", "Full 100%")
            } else {
                label = L10n.t(lang, "充满 100% · 外电直通", "Full 100% · On AC")
            }
        } else {
            label = L10n.t(lang, "充满 100% · 电池供电", "Full 100% · On Battery")
        }
        return StatusDisplayBadge(
            label: label,
            color: flowColor,
            softBg: flowSoftBg,
            displayMode: .full,
            isPulsing: false,
            isOfflineOrPending: false
        )

    case .normalCeiling:
        let label: String
        if st.normalCeilingActive {
            if st.chargeInhibited {
                label = L10n.t(lang, "外电直通 · \(st.normalMaxBatteryPercent)%", "AC Hold · \(st.normalMaxBatteryPercent)%")
            } else if st.adapterBlocked {
                label = L10n.t(lang, "限充维持 · \(st.normalMaxBatteryPercent)%", "Cap Hold · \(st.normalMaxBatteryPercent)%")
            } else {
                label = L10n.t(lang, "充电上限 · \(st.normalMaxBatteryPercent)%", "Limit · \(st.normalMaxBatteryPercent)%")
            }
        } else if plugged {
            label = st.isEffectivelyCharging
                ? L10n.t(lang, "充至上限 \(st.normalMaxBatteryPercent)%", "Charging → \(st.normalMaxBatteryPercent)%")
                : L10n.t(lang, "上限待命 · \(st.normalMaxBatteryPercent)%", "Limit · \(st.normalMaxBatteryPercent)%")
        } else {
            label = L10n.t(lang, "电池供电 · \(st.normalMaxBatteryPercent)%", "On Battery · \(st.normalMaxBatteryPercent)%")
        }
        return StatusDisplayBadge(
            label: label,
            color: flowColor,
            softBg: flowSoftBg,
            displayMode: .normalCeiling,
            isPulsing: false,
            isOfflineOrPending: false
        )

    case .managed:
        switch st.cyclePhase {
        case .discharging:
            let label: String
            if plugged {
                label = st.adapterBlocked
                    ? L10n.t(lang, "放电中 → \(st.minBatteryPercent)%", "Discharging → \(st.minBatteryPercent)%")
                    : L10n.t(lang, "阻断待确认", "Verifying Block")
            } else {
                label = L10n.t(lang, "未插电 · 放电中", "On Battery · Draining")
            }
            return StatusDisplayBadge(
                label: label,
                color: flowColor,
                softBg: flowSoftBg,
                displayMode: .managed,
                isPulsing: true,
                isOfflineOrPending: false
            )

        case .recharging:
            let label: String
            if plugged {
                label = st.isEffectivelyCharging
                    ? L10n.t(lang, "回充中 → \(st.maxBatteryPercent)%", "Recharging → \(st.maxBatteryPercent)%")
                    : L10n.t(lang, "待回充 → \(st.maxBatteryPercent)%", "Waiting → \(st.maxBatteryPercent)%")
            } else {
                label = L10n.t(lang, "未插电 · 待充至 \(st.maxBatteryPercent)%", "Unplugged → \(st.maxBatteryPercent)%")
            }
            return StatusDisplayBadge(
                label: label,
                color: flowColor,
                softBg: flowSoftBg,
                displayMode: .managed,
                isPulsing: true,
                isOfflineOrPending: false
            )

        case .holding:
            let label: String
            if st.maxBatteryPercent >= 100 {
                if plugged {
                    label = st.batteryPercent >= 100
                        ? L10n.t(lang, "已充满 100%", "Full 100%")
                        : L10n.t(lang, "外电直通 · 目标 100%", "On AC · 100%")
                } else {
                    label = L10n.t(lang, "电池供电 · 100%", "On Battery · 100%")
                }
            } else if plugged {
                label = st.chargeInhibited
                    ? L10n.t(lang, "外电直通 · \(st.maxBatteryPercent)%", "AC Hold · \(st.maxBatteryPercent)%")
                    : L10n.t(lang, "已达上限 · \(st.maxBatteryPercent)%", "At Limit · \(st.maxBatteryPercent)%")
            } else {
                label = L10n.t(lang, "电池供电 · \(st.maxBatteryPercent)%", "On Battery · \(st.maxBatteryPercent)%")
            }
            return StatusDisplayBadge(
                label: label,
                color: flowColor,
                softBg: flowSoftBg,
                displayMode: .managed,
                isPulsing: false,
                isOfflineOrPending: false
            )

        case .idle:
            let label = plugged
                ? (st.isEffectivelyCharging ? L10n.t(lang, "充电中", "Charging") : L10n.t(lang, "外电直通", "On AC"))
                : L10n.t(lang, "电池供电", "On Battery")
            return StatusDisplayBadge(
                label: label,
                color: flowColor,
                softBg: flowSoftBg,
                displayMode: .managed,
                isPulsing: false,
                isOfflineOrPending: false
            )
        }
    }
}

struct StatusDotIndicator: View {
    let badge: StatusDisplayBadge
    let isVisible: Bool
    let theme: ThemePalette

    var body: some View {
        let reduceMotion = isReduceMotionEnabled
        let shouldPulse = badge.isPulsing && isVisible && !reduceMotion && !badge.isOfflineOrPending

        ZStack {
            if badge.isOfflineOrPending {
                Circle()
                    .fill(badge.color)
                    .frame(width: 6, height: 6)
            } else {
                switch badge.displayMode {
                case .managed:
                    if shouldPulse {
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { ctx in
                            let t = ctx.date.timeIntervalSinceReferenceDate
                            let wave = 0.5 - 0.5 * cos(t * (2.0 * .pi / 1.8))
                            ZStack {
                                Circle()
                                    .fill(badge.color.opacity(0.42 - 0.30 * wave))
                                    .frame(width: 7.0 + 4.0 * wave, height: 7.0 + 4.0 * wave)
                                Circle()
                                    .fill(badge.color)
                                    .frame(width: 6, height: 6)
                                    .scaleEffect(1.0 + 0.14 * wave)
                            }
                        }
                    } else {
                        Circle()
                            .fill(badge.color)
                            .frame(width: 6, height: 6)
                    }

                case .normalCeiling:
                    Circle()
                        .stroke(badge.color, lineWidth: 1.2)
                        .frame(width: 8.5, height: 8.5)
                    Circle()
                        .fill(badge.color)
                        .frame(width: 3.5, height: 3.5)

                case .full:
                    Circle()
                        .fill(badge.color)
                        .frame(width: 6, height: 6)

                case .off:
                    Circle()
                        .stroke(theme.muted, lineWidth: 1.3)
                        .frame(width: 6.5, height: 6.5)
                }
            }
        }
        .frame(width: 11, height: 11)
    }
}

struct TactileButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    let normalFill: Color
    let hoverFill: Color
    let pressedFill: Color
    let border: Color
    let hoverBorder: Color
    let isHovered: Bool
    let pressScale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let activeFill = configuration.isPressed ? pressedFill : (isHovered ? hoverFill : normalFill)
        let activeBorder = isHovered ? hoverBorder : border
        let reduceMotion = isReduceMotionEnabled
        configuration.label
            .background(shape.fill(activeFill))
            .overlay(shape.stroke(activeBorder, lineWidth: 1))
            .clipShape(shape)
            .contentShape(shape)
            .scaleEffect((configuration.isPressed && !reduceMotion) ? pressScale : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct SurfaceButton<Label: View>: View {
    let id: String
    @ObservedObject var ui: PanelUIState
    let cornerRadius: CGFloat
    let normalFill: Color
    let hoverFill: Color
    let pressedFill: Color
    let border: Color
    let hoverBorder: Color
    let pressScale: CGFloat
    let disabled: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    init(
        id: String,
        ui: PanelUIState,
        cornerRadius: CGFloat = 8,
        normalFill: Color,
        hoverFill: Color,
        pressedFill: Color? = nil,
        border: Color = Color.clear,
        hoverBorder: Color? = nil,
        pressScale: CGFloat = 0.985,
        disabled: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.id = id
        self.ui = ui
        self.cornerRadius = cornerRadius
        self.normalFill = normalFill
        self.hoverFill = hoverFill
        self.pressedFill = pressedFill ?? hoverFill.opacity(0.86)
        self.border = border
        self.hoverBorder = hoverBorder ?? border
        self.pressScale = pressScale
        self.disabled = disabled
        self.action = action
        self.label = label
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isHovered = !disabled && ui.hoveredId == id
        Button(action: action) {
            label()
                .background(Color.black.opacity(0.001))
                .contentShape(shape)
        }
        .buttonStyle(TactileButtonStyle(
            cornerRadius: cornerRadius,
            normalFill: normalFill,
            hoverFill: hoverFill,
            pressedFill: pressedFill,
            border: border,
            hoverBorder: hoverBorder,
            isHovered: isHovered,
            pressScale: pressScale
        ))
        .contentShape(shape)
        .onHover { hovering in
            ui.setHovered(id, hovering)
        }
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
    }
}

struct InfoHintIcon: View {
    let id: String
    let text: String
    let theme: ThemePalette
    @ObservedObject var ui: PanelUIState

    var body: some View {
        let active = ui.tooltip?.id == id
        Image(systemName: "info.circle")
            .font(.system(size: 12, weight: .regular))
            .foregroundColor(active ? theme.accent : theme.muted)
            .frame(width: 20, height: 20)
            .background(
                GeometryReader { geo in
                    theme.hitGhost
                        .onHover { hovering in
                            let rect = geo.frame(in: .named("panelSpace"))
                            ui.setTooltip(id: id, text: text, anchor: rect, hovering: hovering)
                        }
                        .onTapGesture {
                            let rect = geo.frame(in: .named("panelSpace"))
                            ui.setTooltip(id: id, text: text, anchor: rect, hovering: !active)
                        }
                }
            )
            .contentShape(Rectangle())
            .focusable(false)
            .help(text)
    }
}

struct NoticeBannerView: View {
    let notice: NoticeBanner
    let theme: ThemePalette

    var body: some View {
        let (bg, border, textColor): (Color, Color, Color) = {
            switch notice.tone {
            case .info:
                return (theme.card2, theme.line2, theme.fg2)
            case .warning:
                return (theme.card, theme.amber.opacity(0.28), theme.fg2)
            case .error:
                return (theme.card, theme.red.opacity(0.32), theme.fg)
            }
        }()

        HStack(spacing: 7) {
            switch notice.tone {
            case .info:
                Circle()
                    .fill(theme.accent)
                    .frame(width: 5.5, height: 5.5)
            case .warning:
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(theme.amber.opacity(0.92))
            case .error:
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(theme.red)
            }
            Text(notice.text)
                .font(.system(size: 12, weight: .regular).monospacedDigit())
                .foregroundColor(textColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(bg)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let n = nextValue()
        if n > 0 { value = n }
    }
}

private struct MonitorBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let n = nextValue()
        if n > 0 { value = n }
    }
}

private struct SettingsBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let n = nextValue()
        if n > 0 { value = n }
    }
}

private struct FooterHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let n = nextValue()
        if n > 0 { value = n }
    }
}

struct PowerPanelView: View {
    @ObservedObject var vm: MonitorViewModel
    @ObservedObject var ui: PanelUIState
    @ObservedObject var rangeCtl: RangeCtl
    @ObservedObject var prefs: AppPreferences

    private let panelWidth: CGFloat = 356

    private var theme: ThemePalette { prefs.palette }
    private var lang: ResolvedLanguage { prefs.lang }

    var body: some View {
        let theme = prefs.palette
        let reduceMotion = isReduceMotionEnabled
        let availBodyH = max(100, ui.availableBodyHeight)
        let monitorNeedsScroll = ui.monitorBodyHeight > availBodyH + 1.0
        let settingsNeedsScroll = ui.settingsBodyHeight > availBodyH + 1.0

        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, 12)
                    .padding(.top, 11)
                    .padding(.bottom, 10)
                    .background(heightReader(HeaderHeightKey.self))

                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        Group {
                            if ui.showingSettings {
                                scrollableIfNeeded(needsScroll: settingsNeedsScroll, availHeight: availBodyH) {
                                    SettingsView(vm: vm, ui: ui, prefs: prefs)
                                        .padding(.horizontal, 12)
                                        .padding(.bottom, 12)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .background(heightReader(SettingsBodyHeightKey.self))
                                }
                                .transition(.opacity)
                            } else {
                                scrollableIfNeeded(needsScroll: monitorNeedsScroll, availHeight: availBodyH) {
                                    monitorContent
                                        .padding(.horizontal, 12)
                                        .padding(.bottom, 12)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .background(heightReader(MonitorBodyHeightKey.self))
                                }
                                .transition(.opacity)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: ui.showingSettings)
                    }
                    .clipped()

                footerBar
                    .background(heightReader(FooterHeightKey.self))
            }

            if let tip = ui.tooltip {
                floatingTooltipOverlay(tip)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "panelSpace")
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.bg)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.outerBorder, lineWidth: 1)
        )
        .preferredColorScheme(prefs.appearance.colorScheme)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: ui.tooltip?.id)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: prefs.isDark)
        .onPreferenceChange(HeaderHeightKey.self) { ui.updateHeaderHeight($0) }
        .onPreferenceChange(MonitorBodyHeightKey.self) { ui.updateBodyHeight($0, forSettings: false) }
        .onPreferenceChange(SettingsBodyHeightKey.self) { ui.updateBodyHeight($0, forSettings: true) }
        .onPreferenceChange(FooterHeightKey.self) { ui.updateFooterHeight($0) }
    }

    @ViewBuilder
    private func scrollableIfNeeded<Content: View>(
        needsScroll: Bool,
        availHeight: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if needsScroll {
            ScrollView(.vertical, showsIndicators: true) {
                content()
            }
            .frame(height: availHeight)
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [theme.bg.opacity(0.0), theme.bg],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 12)
                .allowsHitTesting(false)
            }
        } else {
            content()
        }
    }

    private func heightReader<K: PreferenceKey>(_ key: K.Type) -> some View where K.Value == CGFloat {
        GeometryReader { geo in
            Color.clear.preference(key: key, value: geo.size.height)
        }
    }

    private var headerBar: some View {
        let reduceMotion = isReduceMotionEnabled
        return HStack(spacing: 8) {
            if ui.showingSettings {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(theme.fg2)
                        .frame(width: 22, height: 22)
                        .background(theme.pill)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    Text(prefs.t("设置", "Settings"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(theme.fg)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: headerSymbol)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(headerSymbolColor)
                        .frame(width: 24, height: 24)
                        .background(headerSymbolBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: headerSymbol)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: vm.status?.displayControlMode)

                    Text("MacDischarge")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(theme.fg)
                }
            }

            Spacer(minLength: 6)

            statusBadge
        }
        .frame(height: 24)
    }

    private var headerSymbol: String {
        guard let st = vm.status else { return "exclamationmark.triangle.fill" }
        if st.pendingRestore || st.batteryPercent < 0 { return "exclamationmark.triangle.fill" }
        if st.controlMode == .managed {
            switch st.cyclePhase {
            case .discharging:
                return "bolt.slash.fill"
            case .recharging:
                return st.isEffectivelyCharging ? "bolt.fill" : "arrow.triangle.2.circlepath"
            case .holding:
                if st.chargeInhibited { return "pause.circle.fill" }
                return st.isPhysicallyPluggedInHint ? "powerplug.fill" : "battery.100"
            case .idle:
                break
            }
        } else if st.normalCeilingActive {
            if st.chargeInhibited { return "pause.circle.fill" }
            if st.adapterBlocked { return "bolt.slash.fill" }
        }
        if st.isEffectivelyCharging { return "bolt.fill" }
        return "powerplug.fill"
    }

    private var headerSymbolColor: Color {
        resolveStatusBadge(vm.status, theme: theme, lang: lang).color
    }

    private var headerSymbolBg: Color {
        resolveStatusBadge(vm.status, theme: theme, lang: lang).softBg
    }

    private var statusBadge: some View {
        let badge = resolveStatusBadge(vm.status, theme: theme, lang: lang)
        let reduceMotion = isReduceMotionEnabled
        let badgeHelp: String = {
            guard let st = vm.status else { return "" }
            if st.displayControlMode == .off {
                return prefs.t("控电已停用 · 系统默认充电", "Control off · System default charging")
            }
            guard let reason = st.autoRestoredReason else {
                if st.controlMode == .managed && st.cyclePhase == .discharging && st.cycleTransition == "hit_ceiling" {
                    return prefs.t(
                        "区间循环中 · 达到 \(st.maxBatteryPercent)% 上限，正在放电至 \(st.minBatteryPercent)%",
                        "Cycling · Reached \(st.maxBatteryPercent)% ceiling, discharging to \(st.minBatteryPercent)%"
                    )
                }
                return ""
            }
            let pct = st.autoRestoredAtPercent ?? st.minBatteryPercent
            switch reason {
            case "low_battery_floor":
                if st.controlMode == .managed && st.cyclePhase == .recharging {
                    if st.isPhysicallyPluggedInHint && st.isEffectivelyCharging {
                        return prefs.t("区间循环中 · 触达 \(pct)% 下限，正在回充至 \(st.maxBatteryPercent)%", "Cycling · Hit \(pct)% floor, recharging to \(st.maxBatteryPercent)%")
                    }
                    if st.isPhysicallyPluggedInHint {
                        return prefs.t("区间循环中 · 触达 \(pct)% 下限，待回充至 \(st.maxBatteryPercent)%", "Cycling · Hit \(pct)% floor, waiting to recharge to \(st.maxBatteryPercent)%")
                    }
                    return prefs.t("区间循环中 · 触达 \(pct)% 下限（未插电，插电后将回充至 \(st.maxBatteryPercent)%）", "Cycling · Hit \(pct)% floor (unplugged, will recharge to \(st.maxBatteryPercent)% on AC)")
                }
                return prefs.t("触达 \(pct)% 下限，已恢复充电", "Hit \(pct)% floor, charging restored")
            case "cold_boot_low_margin":
                return prefs.t("区间循环中 · 重启后接近下限，正在回充至 \(st.maxBatteryPercent)%", "Cycling · Near floor after reboot, recharging to \(st.maxBatteryPercent)%")
            case "thermal_safety":
                return prefs.t("高温保护介入 · 已暂停放电并恢复供电", "Thermal guard active · Discharging paused")
            case "external_sleep_restored":
                return prefs.t("外部恢复休眠设置 · 已暂停放电并恢复供电", "External tool restored system sleep · Discharging paused")
            default:
                return ""
            }
        }()

        return HStack(spacing: 5) {
            StatusDotIndicator(badge: badge, isVisible: vm.isPanelVisible, theme: theme)
            Text(badge.label)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundColor(badge.color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(badge.softBg)
        .clipShape(Capsule())
        .help(badgeHelp)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: badge.label)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: vm.status?.displayControlMode)
    }

    private var monitorContent: some View {
        VStack(spacing: 8) {
            if let st = vm.status {
                kpiAndBatteryCard(st)
                if st.systemHealthPercent != nil || st.rawHealthPercent != nil || st.cycleCount != nil {
                    batteryHealthCard(st)
                }
                modeControlCard(st)
                if let pending = ui.pendingConfirm, isPendingConfirmApplicable(pending, status: st) {
                    inlineConfirmCard(pending)
                }
                rangeAndClamshellCard(st)
                livePowerChartCard(st)

                if let notice = vm.inlineNotice {
                    NoticeBannerView(notice: notice, theme: theme)
                } else if let sgErr = st.sleepGuardError {
                    let safeErr = localizedErrorMessage(code: nil, fallback: sgErr, lang: prefs.ipcLang)
                    NoticeBannerView(notice: NoticeBanner(text: safeErr, tone: .error), theme: theme)
                } else if let reason = st.autoRestoredReason, let banner = autoRestoreBanner(reason) {
                    NoticeBannerView(notice: banner, theme: theme)
                } else if let cycleBanner = inModeCycleOrOffBanner(st) {
                    NoticeBannerView(notice: cycleBanner, theme: theme)
                }
            } else {
                offlineCard
            }
        }
    }

    private func formatHandshakeSpec(_ st: PowerStatus) -> String {
        var parts: [String] = []
        if st.adapterVoltageMV > 0 && st.adapterCurrentMA > 0 {
            let vStr = st.adapterVoltageMV % 1000 == 0
                ? "\(st.adapterVoltageMV / 1000)V"
                : String(format: "%.1fV", Double(st.adapterVoltageMV) / 1000.0)
            let aVal = Double(st.adapterCurrentMA) / 1000.0
            let aStr = (st.adapterCurrentMA % 1000 == 0) ? String(format: "%.0fA", aVal)
                : ((st.adapterCurrentMA % 100 == 0) ? String(format: "%.1fA", aVal) : String(format: "%.2fA", aVal))
            parts.append("\(vStr)×\(aStr)")
        }
        if st.adapterRatedWatts > 0 {
            parts.append("\(st.adapterRatedWatts)W")
        }
        if st.acPort > 0 {
            parts.append(prefs.t("端口 \(st.acPort)", "Port \(st.acPort)"))
        }
        return parts.joined(separator: " · ")
    }

    private func kpiAndBatteryCard(_ st: PowerStatus) -> some View {
        let battText: String = {
            if st.batteryWatts <= -0.05 { return String(format: "-%.1fW", abs(st.batteryWatts)) }
            if st.batteryWatts >= 0.05 { return String(format: "+%.1fW", st.batteryWatts) }
            return "0.0W"
        }()
        let battColor: Color = st.batteryWatts <= -0.05 ? theme.red
            : (st.batteryWatts >= 0.05 ? theme.green : theme.fg)
        let battSub: String = st.batteryWatts <= -0.05
            ? prefs.t("放电", "Discharging")
            : (st.batteryWatts >= 0.05 ? prefs.t("充电", "Charging") : prefs.t("静置", "Idle"))

        let plugged = st.isPhysicallyPluggedInHint
        let wallText = plugged ? String(format: "%.1fW", st.adapterWatts) : "0W"
        let wallSub = plugged
            ? (st.adapterRatedWatts > 0 ? prefs.t("额定 \(st.adapterRatedWatts)W", "\(st.adapterRatedWatts)W Rated") : prefs.t("已接入", "Connected"))
            : prefs.t("未接电源", "Unplugged")

        let loadText = String(format: "%.1fW", st.systemLoadWatts)
        let loadSub: String = {
            if !plugged || st.adapterBlocked { return "" }
            if st.chargeInhibited { return prefs.t("外电直通", "Passthrough") }
            return prefs.t("外电直供", "AC Direct")
        }()

        let protocolLabel = L10n.adapterProtocol(st.adapterProtocol, lang: lang)
        let handshakeSpec = formatHandshakeSpec(st)
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                kpiCell(title: prefs.t("电池充放", "Battery Flow"), value: battText, valueColor: battColor, sub: battSub)
                    .help(st.batteryTempC.map { String(format: prefs.t("电池温度 %.1f°C", "Battery Temp %.1f°C"), $0) } ?? "")
                Rectangle().fill(theme.line2).frame(width: 1)
                kpiCell(title: prefs.t("适配器输入", "Adapter Input"), value: wallText, valueColor: theme.fg, sub: wallSub)
                Rectangle().fill(theme.line2).frame(width: 1)
                kpiCell(title: prefs.t("整机负载", "System Load"), value: loadText, valueColor: theme.fg, sub: loadSub)
            }
            .frame(minHeight: 68)

            if plugged {
                Rectangle().fill(theme.line2).frame(height: 1)
                HStack(spacing: 6) {
                    Text(protocolLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.accent)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if !handshakeSpec.isEmpty {
                        Text(handshakeSpec)
                            .font(.system(size: 12, weight: .regular).monospacedDigit())
                            .foregroundColor(theme.muted)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }

            Rectangle().fill(theme.line2).frame(height: 1)

            BatteryRangeBarView(status: st, vm: vm, ui: ui, rangeCtl: rangeCtl, prefs: prefs)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

            Rectangle().fill(theme.line2).frame(height: 1)

            liveStatusMetaLine(st)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
        .background(theme.card)
        .overlay(cardShape.stroke(theme.line, lineWidth: 1))
        .clipShape(cardShape)
    }

    private func liveStatusMetaLine(_ st: PowerStatus) -> some View {
        let controllerPart: String = {
            if st.adapterBlocked {
                return prefs.t("外电已阻断", "AC Blocked")
            }
            if st.chargeInhibited {
                return prefs.t("直通停充", "Charge Inhibit")
            }
            if st.adapterControlAvailable {
                return st.isPhysicallyPluggedInHint
                    ? prefs.t("外电已放行", "AC Allowed")
                    : prefs.t("控电待命", "Standby")
            }
            return prefs.t("SMC 只读", "SMC Read-Only")
        }()

        let sleepPart = prefs.t(
            st.sleepDisabledActive ? "防休眠开" : "防休眠关",
            st.sleepDisabledActive ? "Sleep Guard On" : "Sleep Guard Off"
        )

        let prefixText = "\(controllerPart) · \(sleepPart)"

        return HStack(spacing: 0) {
            Text(prefixText)
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(theme.muted)
            if let temp = st.batteryTempC {
                let tempColor = temp >= 44.0 ? theme.red : (temp >= 40.0 ? theme.amber : theme.muted)
                Text(" · ")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(theme.muted)
                Text(String(format: "%.1f°C", temp))
                    .font(.system(size: 12, weight: temp >= 40.0 ? .semibold : .regular).monospacedDigit())
                    .foregroundColor(tempColor)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .help({
            let keyInfo = st.adapterControlAvailable && !st.adapterKey.isEmpty
                ? "\(st.adapterKey): \(st.adapterBlocked ? "0x08" : "0x00")"
                : "SMC"
            return st.chargeInhibitAvailable && !st.chargeInhibitKey.isEmpty
                ? "\(keyInfo) · \(st.chargeInhibitKey)"
                : keyInfo
        }())
    }

    private func batteryHealthCard(_ st: PowerStatus) -> some View {
        let tipText = batteryHealthTooltip(st)
        let sysPctStr = st.systemHealthPercent.map { "\($0)%" } ?? "—"
        let rawPctStr = st.rawHealthPercent.map { String(format: "%.1f%%", $0) } ?? "—"
        let sysMahSub: String? = {
            guard let nom = st.nominalCapacityMAh, let design = st.designCapacityMAh, nom > 0, design > 0 else {
                return nil
            }
            return "\(nom) / \(design) mAh"
        }()
        let rawMahSub: String? = {
            guard let raw = st.rawMaxCapacityMAh, let design = st.designCapacityMAh, raw > 0, design > 0 else {
                return nil
            }
            return "\(raw) / \(design) mAh"
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(prefs.t("电池健康度", "Battery Health"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.fg)

                InfoHintIcon(
                    id: "hint-battery-health",
                    text: tipText,
                    theme: theme,
                    ui: ui
                )

                Spacer(minLength: 4)

                if let cycles = st.cycleCount {
                    Text(prefs.t("\(cycles) 次循环", "\(cycles) cycles"))
                        .font(.system(size: 12, weight: .regular).monospacedDigit())
                        .foregroundColor(theme.muted)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle().fill(theme.line2).frame(height: 1)

            HStack(spacing: 0) {
                healthMetricCell(
                    label: prefs.t("系统健康度", "System Health"),
                    value: sysPctStr,
                    sub: sysMahSub,
                    tooltip: tipText
                )
                Rectangle().fill(theme.line2).frame(width: 1)
                healthMetricCell(
                    label: prefs.t("真实健康度", "True Health"),
                    value: rawPctStr,
                    sub: rawMahSub,
                    tooltip: tipText
                )
            }
        }
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func healthMetricCell(label: String, value: String, sub: String?, tooltip: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.muted)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(value)
                    .font(.system(size: 15, weight: .bold).monospacedDigit())
                    .foregroundColor(theme.fg)
                    .lineLimit(1)
            }
            if let sub = sub {
                Text(sub)
                    .font(.system(size: 12, weight: .regular).monospacedDigit())
                    .foregroundColor(theme.faint)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .help(tooltip)
    }

    private func batteryHealthTooltip(_ st: PowerStatus) -> String {
        let design = st.designCapacityMAh.map { "\($0) mAh" } ?? "-- mAh"
        let nominal = st.nominalCapacityMAh.map { "\($0) mAh" } ?? "-- mAh"
        let raw = st.rawMaxCapacityMAh.map { "\($0) mAh" } ?? "-- mAh"
        return prefs.t(
            "系统健康度：标称满充容量 NominalChargeCapacity (\(nominal)) ÷ 设计容量 DesignCapacity (\(design))，与 macOS「系统设置 → 电池」口径一致（经系统平滑修正）。\n真实健康度：传感器实时满充容量 AppleRawMaxCapacity (\(raw)) ÷ 设计容量 (\(design))，随温度与充放校准小幅波动。\n注：数据仅供参考，最终健康度请以 Apple 官方检测为准。",
            "System Health: NominalChargeCapacity (\(nominal)) ÷ DesignCapacity (\(design)), matching macOS Battery Settings (system-smoothed).\nTrue Health: Live BMS AppleRawMaxCapacity (\(raw)) ÷ DesignCapacity (\(design)); fluctuates slightly with temperature and calibration.\nFor reference only — official Apple diagnostics govern battery service."
        )
    }

    private func kpiCell(title: String, value: String, valueColor: Color, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(theme.muted)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundColor(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if !sub.isEmpty {
                Text(sub)
                    .font(.system(size: 12, weight: .regular).monospacedDigit())
                    .foregroundColor(theme.faint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func modeControlCard(_ st: PowerStatus) -> some View {
        let activeMode = st.displayControlMode
        let controlEnabled = activeMode != .off
        let modes: [(mode: DisplayControlMode, id: String, title: String)] = [
            (.managed, "mode-managed", prefs.t("区间循环", "Cycle")),
            (.normalCeiling, "mode-normal-ceiling", prefs.t("充电上限", "Limit")),
            (.full, "mode-full", prefs.t("充满 100%", "Full 100%"))
        ]
        let selectedIndex = modes.firstIndex(where: { $0.mode == activeMode })

        let reduceMotion = isReduceMotionEnabled
        let slideAnim: Animation? = reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)

        let isManaged = st.controlMode == .managed
        let hasBatt = st.batteryPercent >= 0
        let isDischargingActive = isManaged && st.cyclePhase == .discharging
        let isRechargingActive = isManaged && st.cyclePhase == .recharging
        let canDischargeNow = isManaged
            && (st.cyclePhase == .recharging || st.cyclePhase == .holding)
            && !st.pendingRestore
            && hasBatt
            && st.batteryPercent > st.minBatteryPercent
            && st.adapterControlAvailable
        let canRechargeNow = isManaged
            && (st.cyclePhase == .discharging || st.cyclePhase == .holding)
            && !st.pendingRestore
            && hasBatt
            && st.batteryPercent < st.maxBatteryPercent

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(prefs.t("控电模式", "Charging Mode"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.fg)
                    .lineLimit(1)

                Spacer(minLength: 4)

                let canActivateControl = st.adapterControlAvailable || st.chargeInhibitAvailable
                SurfaceButton(
                    id: "mode-control-toggle",
                    ui: ui,
                    cornerRadius: 6,
                    normalFill: theme.hitGhost,
                    hoverFill: theme.hoverTint,
                    pressedFill: theme.pressedTint,
                    pressScale: 0.985,
                    disabled: vm.isBusy || (!controlEnabled && !canActivateControl)
                ) {
                    rangeCtl.cancelDrag()
                    if controlEnabled {
                        if prefs.isConfirmDismissed(.off) {
                            ui.clearPendingConfirm()
                            vm.setDisplayMode(.off)
                        } else {
                            ui.requestConfirm(.off)
                        }
                    } else if canActivateControl {
                        ui.clearPendingConfirm()
                        vm.setDisplayMode(.normalCeiling)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(prefs.t("启用控电", "Active"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(controlEnabled ? theme.fg2 : theme.muted)
                            .lineLimit(1)

                        toggleSwitchPill(isOn: controlEnabled)
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                }
                .accessibilityLabel(prefs.t("启用控电", "Enable Control"))
                .accessibilityValue(controlEnabled ? prefs.t("已启用", "On") : prefs.t("已停用", "Off"))
            }
            .padding(.leading, 12)
            .padding(.trailing, 7)
            .padding(.vertical, 5)

            Rectangle().fill(theme.line2).frame(height: 1)

            VStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    if let selectedIndex = selectedIndex {
                        GeometryReader { geo in
                            let gap: CGFloat = 2
                            let count = CGFloat(modes.count)
                            let segW = max(0, (geo.size.width - gap * (count - 1)) / count)
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .fill(theme.segmentActiveBg)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                        .stroke(theme.subtleBorder, lineWidth: 0.75)
                                )
                                .shadow(color: theme.isDark ? Color.clear : Color.black.opacity(0.08), radius: 1.5, x: 0, y: 0.5)
                                .frame(width: segW, height: 28)
                                .offset(x: CGFloat(selectedIndex) * (segW + gap))
                                .animation(slideAnim, value: selectedIndex)
                        }
                        .frame(height: 28)
                        .allowsHitTesting(false)
                    }

                    HStack(spacing: 2) {
                        ForEach(modes, id: \.id) { item in
                            let isActive = (item.mode == activeMode)
                            let needsAdapter = (item.mode == .managed && !st.adapterControlAvailable)
                                || (item.mode == .normalCeiling && !st.adapterControlAvailable && !st.chargeInhibitAvailable)
                            modeButton(
                                id: item.id,
                                title: item.title,
                                active: isActive,
                                fg: theme.fg,
                                disabled: vm.isBusy || needsAdapter,
                                slideAnim: slideAnim
                            ) {
                                if !isActive { rangeCtl.cancelDrag() }
                                ui.clearPendingConfirm()
                                vm.setDisplayMode(item.mode)
                            }
                        }
                    }
                }
                .padding(3)
                .background(theme.segmentTrack)
                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(theme.line2, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))

                HStack(spacing: 8) {
                    dischargeOutlineButton(
                        active: isDischargingActive,
                        disabled: vm.isBusy || !canDischargeNow,
                        batteryPercent: st.batteryPercent,
                        minPercent: st.minBatteryPercent
                    ) {
                        rangeCtl.cancelDrag()
                        if prefs.isConfirmDismissed(.dischargeNow) {
                            ui.clearPendingConfirm()
                            vm.forceDischarge()
                        } else {
                            ui.requestConfirm(.dischargeNow)
                        }
                    }

                    rechargeActionButton(
                        active: isRechargingActive,
                        isPrimaryNext: isManaged && st.cyclePhase == .discharging && canRechargeNow,
                        disabled: vm.isBusy || !canRechargeNow,
                        batteryPercent: st.batteryPercent,
                        maxPercent: st.maxBatteryPercent
                    ) {
                        rangeCtl.cancelDrag()
                        ui.clearPendingConfirm()
                        vm.forceRecharge()
                    }
                }
            }
            .padding(8)
        }
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func toggleSwitchPill(isOn: Bool) -> some View {
        let reduceMotion = isReduceMotionEnabled
        return ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? theme.green.opacity(theme.isDark ? 0.88 : 0.92) : theme.toggleTrackOff)
                .frame(width: 30, height: 17)
            Circle()
                .fill(theme.toggleKnob)
                .frame(width: 13, height: 13)
                .padding(2)
                .shadow(color: Color.black.opacity(0.24), radius: 1, y: 0.5)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isOn)
    }

    private func dischargeOutlineButton(
        active: Bool,
        disabled: Bool,
        batteryPercent: Int,
        minPercent: Int,
        action: @escaping () -> Void
    ) -> some View {
        let isVisuallyDisabled = disabled || active
        let atFloor = !active && batteryPercent >= 0 && batteryPercent <= minPercent
        let label: String = {
            if active {
                return prefs.t("放电中", "Discharging")
            }
            if atFloor {
                return prefs.t("已达 \(minPercent)% 下限", "At \(minPercent)% Floor")
            }
            return prefs.t("立即放电", "Discharge Now")
        }()
        let helpText: String = {
            if active {
                return prefs.t("当前正在阻断外电并放电中", "Currently blocking AC and discharging")
            }
            if atFloor {
                return prefs.t(
                    "当前电量已达 \(minPercent)% 保护下限；回充至更高电量后可再次手动放电",
                    "Battery is at or below \(minPercent)% floor; recharge higher to discharge again"
                )
            }
            return prefs.t("在区间循环中立即阻断外电并放电", "Block AC and discharge now in Range Cycle mode")
        }()

        return SurfaceButton(
            id: "quick-discharge-now",
            ui: ui,
            cornerRadius: 7,
            normalFill: theme.hitGhost,
            hoverFill: isVisuallyDisabled ? theme.hitGhost : theme.hoverTint,
            pressedFill: isVisuallyDisabled ? theme.hitGhost : theme.pressedTint,
            border: !isVisuallyDisabled ? theme.red.opacity(0.45) : theme.subtleBorder,
            hoverBorder: !isVisuallyDisabled ? theme.red.opacity(0.70) : theme.subtleHoverBorder,
            pressScale: isVisuallyDisabled ? 1.0 : 0.985,
            disabled: isVisuallyDisabled,
            action: {
                if !isVisuallyDisabled {
                    action()
                }
            }
        ) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.slash.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
            }
            .foregroundColor(!isVisuallyDisabled ? theme.red : theme.muted)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .padding(.horizontal, 6)
        }
        .help(helpText)
    }

    private func rechargeActionButton(
        active: Bool,
        isPrimaryNext: Bool,
        disabled: Bool,
        batteryPercent: Int,
        maxPercent: Int,
        action: @escaping () -> Void
    ) -> some View {
        let isVisuallyDisabled = disabled || active
        let atCeiling = !active && batteryPercent >= maxPercent
        let normalBg = isPrimaryNext ? theme.accentSoft : theme.pill
        let hoverBg = isPrimaryNext ? theme.accentSoft.opacity(0.84) : theme.pillHover
        let border = isPrimaryNext ? theme.accent.opacity(0.45) : theme.subtleBorder
        let fg = isPrimaryNext ? theme.accent : (isVisuallyDisabled ? theme.muted : theme.fg2)
        let label: String = {
            if active {
                return prefs.t("回充中", "Recharging")
            }
            if atCeiling {
                return prefs.t("已达 \(maxPercent)% 上限", "At \(maxPercent)% Ceiling")
            }
            return prefs.t("立即回充", "Recharge Now")
        }()
        let helpText: String = {
            if active {
                return prefs.t("当前正在恢复供电并回充至 \(maxPercent)%", "Currently recharging toward \(maxPercent)%")
            }
            if atCeiling {
                return prefs.t(
                    "当前电量已达 \(maxPercent)% 目标上限；低于 \(maxPercent)% 可手动回充，如需停止放电保持供电请切换上方「充电上限」",
                    "Already at \(maxPercent)% ceiling; unlocks below \(maxPercent)% or switch to Limit mode above"
                )
            }
            return prefs.t("暂停放电，立即回充至 \(maxPercent)%", "Pause discharging and recharge to \(maxPercent)%")
        }()

        return SurfaceButton(
            id: "quick-recharge-now",
            ui: ui,
            cornerRadius: 7,
            normalFill: normalBg,
            hoverFill: isVisuallyDisabled ? normalBg : hoverBg,
            pressedFill: isVisuallyDisabled ? normalBg : hoverBg,
            border: border,
            hoverBorder: isPrimaryNext ? theme.accent.opacity(0.70) : theme.subtleHoverBorder,
            pressScale: isVisuallyDisabled ? 1.0 : 0.985,
            disabled: isVisuallyDisabled,
            action: {
                if !isVisuallyDisabled {
                    action()
                }
            }
        ) {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
            }
            .foregroundColor(fg)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .padding(.horizontal, 6)
        }
        .help(helpText)
    }

    private func modeButton(
        id: String,
        title: String,
        active: Bool,
        fg: Color,
        disabled: Bool,
        slideAnim: Animation?,
        action: @escaping () -> Void
    ) -> some View {
        SurfaceButton(
            id: id,
            ui: ui,
            cornerRadius: 6.5,
            normalFill: theme.hitGhost,
            hoverFill: active ? theme.hitGhost : theme.hoverTint,
            pressedFill: active ? theme.hitGhost : theme.pressedTint,
            border: Color.clear,
            hoverBorder: Color.clear,
            disabled: disabled,
            action: action
        ) {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.88)
                .foregroundColor(active ? fg : theme.muted)
                .animation(slideAnim, value: active)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
        .frame(maxWidth: .infinity)
    }

    private func rangeAndClamshellCard(_ st: PowerStatus) -> some View {
        let minPct = max(AppConstants.minAllowedBatteryPercent, min(80, st.minBatteryPercent))
        let maxPct = max(30, min(100, st.maxBatteryPercent))
        let normalMax = max(50, min(100, st.normalMaxBatteryPercent))
        let maxAllowedMin = min(80, maxPct - 20)
        let minAllowedMax = max(30, minPct + 20)
        let keepAwake = st.clamshellKeepAwake
        let expInst = st.apiVersion >= 2 ? st.instanceId : nil
        let expRev = st.apiVersion >= 2 ? st.stateRev : nil

        return VStack(alignment: .leading, spacing: 0) {
            Text(prefs.t("充放电区间与唤醒", "Range & Clamshell"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(theme.fg)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

            Rectangle().fill(theme.line2).frame(height: 1)

            HStack(spacing: 0) {
                boundStepperCell(
                    id: "step-min",
                    label: prefs.t("保护下限", "Min Floor"),
                    value: minPct,
                    low: AppConstants.minAllowedBatteryPercent,
                    high: maxAllowedMin
                ) { nextMin in
                    rangeCtl.cancelDrag()
                    vm.setRangeConfig(
                        minPercent: nextMin,
                        maxPercent: maxPct,
                        expectedInstanceId: expInst,
                        expectedStateRev: expRev
                    )
                }

                Rectangle().fill(theme.line2).frame(width: 1)

                boundStepperCell(
                    id: "step-max",
                    label: prefs.t("目标上限", "Max Target"),
                    value: maxPct,
                    low: minAllowedMax,
                    high: 100
                ) { nextMax in
                    rangeCtl.cancelDrag()
                    vm.setRangeConfig(
                        minPercent: minPct,
                        maxPercent: nextMax,
                        expectedInstanceId: expInst,
                        expectedStateRev: expRev
                    )
                }

                Rectangle().fill(theme.line2).frame(width: 1)

                boundStepperCell(
                    id: "step-normal-max",
                    label: prefs.t("充电上限", "Charge Limit"),
                    value: normalMax,
                    low: 50,
                    high: 100
                ) { nextCap in
                    rangeCtl.cancelDrag()
                    vm.setNormalMaxConfig(
                        nextCap,
                        expectedInstanceId: expInst,
                        expectedStateRev: expRev
                    )
                }
            }

            Rectangle().fill(theme.line2).frame(height: 1)

            HStack(spacing: 4) {
                let ipcLang = IPCLanguage.from(prefs.t("zh", "en"))
                let sleepState = vm.status?.clamshellSleepDisplayState ?? (keepAwake ? .standbyManaged : .offUnmanaged)
                let sleepBadgeText = vm.status?.localizedClamshellBadge(lang: ipcLang)
                    ?? (keepAwake
                        ? prefs.t("待命 · 放电托管", "Standby · Managed")
                        : prefs.t("未开启 · 未托管", "Off · Unmanaged"))
                let sleepDetailText = vm.status?.localizedClamshellDetail(lang: ipcLang)
                    ?? prefs.t("未开启 · 未托管（合盖正常休眠）", "Off · Unmanaged (normal lid sleep)")
                let sleepBadgeFg: Color = {
                    switch sleepState {
                    case .activeManaged: return theme.green
                    case .activeExternalManagedOn, .activeExternalUnmanaged: return theme.accent
                    case .standbyManaged: return theme.amber
                    case .offUnmanaged: return theme.muted
                    }
                }()
                let sleepBadgeBg: Color = {
                    switch sleepState {
                    case .activeManaged: return theme.greenSoft
                    case .activeExternalManagedOn, .activeExternalUnmanaged: return theme.accentSoft
                    case .standbyManaged: return theme.amberSoft
                    case .offUnmanaged: return theme.pill
                    }
                }()
                let clamshellHintText = prefs.t(
                    "\(sleepDetailText)。右侧开关控制是否由 MacDischarge 在阻断供电放电期间自动托管防休眠（不覆盖外部已开启的系统设置）。",
                    "\(sleepDetailText). Toggle controls whether MacDischarge auto-manages sleep prevention while AC is blocked (never clobbers external settings)."
                )

                SurfaceButton(
                    id: "card-clamshell-toggle",
                    ui: ui,
                    cornerRadius: 0,
                    normalFill: theme.hitGhost,
                    hoverFill: theme.rowHoverTint,
                    pressedFill: theme.rowPressedTint,
                    pressScale: 1.0,
                    disabled: vm.isBusy,
                    action: {
                        vm.setClamshell(!keepAwake)
                    }
                ) {
                    HStack(spacing: 6) {
                        Text(prefs.t("合盖保持唤醒", "Keep Awake Closed"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(theme.fg)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text(sleepBadgeText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(sleepBadgeFg)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(sleepBadgeBg))

                        toggleSwitchPill(isOn: keepAwake)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .frame(height: 36)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel(prefs.t("合盖保持唤醒", "Keep Awake Closed"))
                .accessibilityValue("\(sleepBadgeText) · \(keepAwake ? prefs.t("托管开启", "Managed On") : prefs.t("托管关闭", "Managed Off"))")

                InfoHintIcon(
                    id: "hint-card-clamshell",
                    text: clamshellHintText,
                    theme: theme,
                    ui: ui
                )
                .padding(.trailing, 8)
            }

            Rectangle().fill(theme.line2).frame(height: 1)

            Text(prefs.t(
                "上下限间隔需 ≥ 20%（下限 10–80%，上限 30–100%）",
                "Requires Max − Min ≥ 20% (10–80% floor, 30–100% ceiling)."
            ))
            .font(.system(size: 12, weight: .regular))
            .foregroundColor(theme.faint)
            .lineLimit(1)
            .minimumScaleFactor(0.86)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func boundStepperCell(
        id: String,
        label: String,
        value: Int,
        low: Int,
        high: Int,
        onStep: @escaping (Int) -> Void
    ) -> some View {
        let canDec = !vm.isBusy && value > low
        let canInc = !vm.isBusy && value < high

        return VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(theme.muted)
                .lineLimit(1)

            HStack(spacing: 3) {
                SurfaceButton(
                    id: "\(id)-dec",
                    ui: ui,
                    cornerRadius: 5,
                    normalFill: theme.pill,
                    hoverFill: theme.pillHover,
                    border: theme.subtleBorder,
                    hoverBorder: theme.subtleHoverBorder,
                    disabled: !canDec,
                    action: { onStep(max(low, value - 5)) }
                ) {
                    Text("−")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.fg2)
                        .frame(width: 22, height: 22)
                }

                Spacer(minLength: 1)

                Text("\(value)%")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(theme.fg)
                    .lineLimit(1)

                Spacer(minLength: 1)

                SurfaceButton(
                    id: "\(id)-inc",
                    ui: ui,
                    cornerRadius: 5,
                    normalFill: theme.pill,
                    hoverFill: theme.pillHover,
                    border: theme.subtleBorder,
                    hoverBorder: theme.subtleHoverBorder,
                    disabled: !canInc,
                    action: { onStep(min(high, value + 5)) }
                ) {
                    Text("+")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.fg2)
                        .frame(width: 22, height: 22)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
    }

    private func isPendingConfirmApplicable(_ action: HighImpactAction, status st: PowerStatus) -> Bool {
        switch action {
        case .dischargeNow:
            return st.controlMode == .managed
                && (st.cyclePhase == .recharging || st.cyclePhase == .holding)
                && !st.pendingRestore
                && st.batteryPercent > st.minBatteryPercent
                && st.adapterControlAvailable
        case .off:
            return st.displayControlMode != .off || st.pendingRestore
        }
    }

    private func inlineConfirmCard(_ action: HighImpactAction) -> some View {
        let isDischarge = (action == .dischargeNow)
        let accentColor = isDischarge ? theme.red : theme.amber
        let accentSoft = isDischarge ? theme.redSoft : theme.amberSoft
        let iconName = isDischarge ? "bolt.slash.circle.fill" : "exclamationmark.triangle.fill"
        let promptText = isDischarge
            ? prefs.t(
                "即使连接电源也立即阻断充电、改用电池供电？（触达下限或高温保护时自动恢复供电）",
                "Block AC and use battery now, even while plugged in? (Auto-restores at floor limit or thermal guard.)"
            )
            : prefs.t(
                "停用控电并交还 macOS 系统默认充电至 100%？",
                "Turn off power control and restore macOS default charging to 100%?"
            )
        let confirmLabel = isDischarge
            ? prefs.t("立即放电", "Discharge Now")
            : prefs.t("停用控电", "Turn Off")

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accentColor)
                    .padding(.top, 1)
                Text(promptText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(theme.fg)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                SurfaceButton(
                    id: "confirm-dont-remind",
                    ui: ui,
                    cornerRadius: 6,
                    normalFill: theme.hitGhost,
                    hoverFill: theme.hoverTint,
                    border: Color.clear,
                    action: {
                        ui.dontAskAgainChecked.toggle()
                    }
                ) {
                    HStack(spacing: 4) {
                        Image(systemName: ui.dontAskAgainChecked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(ui.dontAskAgainChecked ? theme.accent : theme.muted)
                        Text(prefs.t("不再提醒", "Don't ask again"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.fg2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 24)
                }

                Spacer(minLength: 4)

                SurfaceButton(
                    id: "confirm-cancel",
                    ui: ui,
                    cornerRadius: 6,
                    normalFill: theme.pill,
                    hoverFill: theme.pillHover,
                    border: theme.subtleBorder,
                    hoverBorder: theme.subtleHoverBorder,
                    action: {
                        ui.clearPendingConfirm()
                    }
                ) {
                    Text(prefs.t("取消", "Cancel"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.fg2)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                }

                SurfaceButton(
                    id: "confirm-proceed",
                    ui: ui,
                    cornerRadius: 6,
                    normalFill: accentSoft,
                    hoverFill: accentSoft.opacity(0.85),
                    border: accentColor.opacity(0.38),
                    hoverBorder: accentColor.opacity(0.68),
                    disabled: vm.isBusy,
                    action: {
                        if ui.dontAskAgainChecked {
                            prefs.dismissConfirm(action)
                        }
                        ui.clearPendingConfirm()
                        switch action {
                        case .dischargeNow:
                            vm.forceDischarge()
                        case .off:
                            vm.setDisplayMode(.off)
                        }
                    }
                ) {
                    Text(confirmLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(accentColor)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                }
            }
        }
        .padding(10)
        .background(theme.card)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(accentColor.opacity(theme.isDark ? 0.42 : 0.36), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func livePowerChartCard(_ st: PowerStatus) -> some View {
        let samples = vm.history
        let peak = max(15.0, (samples.map { abs($0.batteryWatts) }.max() ?? 15.0) * 1.15)
        let peakLabel = String(format: "%.0fW", peak)
        let midLabel = String(format: "%.0fW", peak / 2.0)

        let hoverSummary: String? = {
            guard let idx = ui.hoveredBarIndex, idx >= 0, idx < samples.count else { return nil }
            let s = samples[idx]
            let ago = samples.count - 1 - idx
            let wStr = s.batteryWatts <= -0.05
                ? String(format: "-%.1fW", abs(s.batteryWatts))
                : (s.batteryWatts >= 0.05 ? String(format: "+%.1fW", s.batteryWatts) : "0.0W")
            return ago == 0
                ? prefs.t("当前 \(wStr)", "Now \(wStr)")
                : prefs.t("\(ago)秒前 \(wStr)", "\(ago)s ago \(wStr)")
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(prefs.t("功率趋势", "Power Trend"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(theme.fg)
                Spacer()
                if let hText = hoverSummary {
                    Text(hText)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundColor(theme.fg)
                } else {
                    HStack(spacing: 10) {
                        legendDot(color: theme.red, text: prefs.t("放电", "Drain"))
                        legendDot(color: theme.green, text: prefs.t("充电", "Charge"))
                    }
                }
            }

            HStack(alignment: .bottom, spacing: 6) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(peakLabel)
                    Spacer(minLength: 0)
                    Text(midLabel)
                    Spacer(minLength: 0)
                    Text("0W")
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundColor(theme.faint)
                .frame(width: 36, height: 54)

                ZStack(alignment: .bottomLeading) {
                    VStack {
                        dashedLine
                        Spacer()
                        dashedLine
                        Spacer()
                        dashedLine
                    }
                    .frame(height: 52)

                    HStack(alignment: .bottom, spacing: 2.5) {
                        let padCount = max(0, 36 - samples.count)
                        ForEach(0..<padCount, id: \.self) { _ in
                            Color.clear
                                .frame(maxWidth: .infinity, minHeight: 1, maxHeight: 1)
                        }
                        ForEach(Array(samples.enumerated()), id: \.element.id) { idx, s in
                            let ratio = min(1.0, max(0.05, abs(s.batteryWatts) / peak))
                            let isHov = ui.hoveredBarIndex == idx
                            let barColor = s.batteryWatts <= -0.05 ? theme.red
                                : (s.batteryWatts >= 0.05 ? theme.green : theme.faint)
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(barColor.opacity(isHov ? 1.0 : (theme.isDark ? 0.80 : 0.86)))
                                    .frame(height: max(3.0, CGFloat(ratio) * 50.0))
                            }
                            .frame(maxWidth: .infinity, maxHeight: 52)
                            .background(isHov ? theme.chartHoverBg : theme.hitGhost)
                            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering {
                                    ui.hoveredBarIndex = idx
                                } else if ui.hoveredBarIndex == idx {
                                    ui.hoveredBarIndex = nil
                                }
                            }
                        }
                    }
                    .frame(height: 52, alignment: .bottom)
                }
            }
        }
        .padding(10)
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var dashedLine: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: geo.size.width, y: 0))
            }
            .stroke(style: StrokeStyle(lineWidth: 0.6, dash: [2, 3]))
            .foregroundColor(theme.chartGridLine)
        }
        .frame(height: 1)
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 12)).foregroundColor(theme.faint)
        }
    }

    private var offlineCard: some View {
        VStack(spacing: 9) {
            Text(prefs.t("后台服务未运行", "Daemon Not Running"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(theme.amber)
            Text(prefs.t("请运行 sudo ./scripts/install.sh 启动后台服务", "Run sudo ./scripts/install.sh to start the daemon"))
                .font(.system(size: 12))
                .foregroundColor(theme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func floatingTooltipOverlay(_ tip: TooltipState) -> some View {
        let boxWidth: CGFloat = 256
        let placeBelow = tip.anchor.minY < 96
        let clampedCenterX = max(boxWidth / 2 + 10, min(panelWidth - boxWidth / 2 - 10, tip.anchor.midX))
        let leftX = clampedCenterX - boxWidth / 2

        return Group {
            if placeBelow {
                tooltipCard(tip.text, width: boxWidth)
                    .offset(x: leftX, y: tip.anchor.maxY + 6)
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    tooltipCard(tip.text, width: boxWidth)
                }
                .frame(height: max(36, tip.anchor.minY - 6), alignment: .bottom)
                .offset(x: leftX, y: 0)
            }
        }
        .zIndex(100)
    }

    private func tooltipCard(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .regular))
            .foregroundColor(theme.fg)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(width: width, alignment: .leading)
            .background(theme.tooltipBg)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(theme.tooltipBorder, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .shadow(color: theme.tooltipShadow, radius: 8, y: 3)
    }

    private var footerBar: some View {
        let needsRestoreAction: Bool = {
            guard let st = vm.status else { return false }
            return st.controlMode == .managed
                || st.normalCeilingEnabled
                || st.adapterBlocked
                || st.chargeInhibited
                || st.normalCeilingActive
                || st.pendingRestore
        }()

        let reduceMotion = isReduceMotionEnabled
        return VStack(spacing: 0) {
            Rectangle().fill(theme.line2).frame(height: 1)
            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    SurfaceButton(
                        id: "footer-settings",
                        ui: ui,
                        cornerRadius: 6,
                        normalFill: theme.hitGhost,
                        hoverFill: theme.pill,
                        border: Color.clear,
                        hoverBorder: theme.subtleBorder,
                        action: { ui.toggleSettings(true) }
                    ) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(theme.muted)
                            .frame(width: 28, height: 26)
                    }
                    .help(prefs.t("设置", "Settings"))
                    .opacity(ui.showingSettings ? 0.0 : 1.0)
                    .allowsHitTesting(!ui.showingSettings)
                    .accessibilityHidden(ui.showingSettings)

                    SurfaceButton(
                        id: "footer-back",
                        ui: ui,
                        cornerRadius: 6,
                        normalFill: theme.pill,
                        hoverFill: theme.pillHover,
                        border: theme.subtleBorder,
                        hoverBorder: theme.subtleHoverBorder,
                        action: { ui.toggleSettings(false) }
                    ) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(theme.muted)
                            Text(prefs.t("返回", "Back"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(theme.fg)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                    }
                    .help(prefs.t("返回监控面板", "Back to Monitor"))
                    .opacity(ui.showingSettings ? 1.0 : 0.0)
                    .allowsHitTesting(ui.showingSettings)
                    .accessibilityHidden(!ui.showingSettings)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: ui.showingSettings)

                Spacer()

                if needsRestoreAction {
                    SurfaceButton(
                        id: "footer-restore-quit",
                        ui: ui,
                        cornerRadius: 6,
                        normalFill: theme.hitGhost,
                        hoverFill: theme.pill,
                        disabled: vm.isBusy,
                        action: { vm.restoreAndQuit() }
                    ) {
                        Text(prefs.t("恢复并退出", "Restore & Quit"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.fg2)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                    }
                }

                SurfaceButton(
                    id: "footer-quit",
                    ui: ui,
                    cornerRadius: 6,
                    normalFill: theme.hitGhost,
                    hoverFill: theme.pill,
                    action: { vm.quitOnly() }
                ) {
                    Text(prefs.t("退出", "Quit"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.fg2)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                }
                .help(prefs.t("仅退出菜单栏，后台保护继续运行", "Quit menu bar app only; background daemon keeps running"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.card2)
        }
    }

    private func autoRestoreBanner(_ reason: String) -> NoticeBanner? {
        switch reason {
        case "battery_unreadable":
            return NoticeBanner(
                text: prefs.t("电量读数异常 · 已安全恢复供电", "Battery reading unavailable · AC restored safely"),
                tone: .error
            )
        case "thermal_safety":
            return NoticeBanner(
                text: prefs.t("高温保护介入 · 已暂停放电并恢复供电（降至 41°C 以下可恢复）", "Thermal guard active · Discharging paused (cools to <= 41°C to resume)"),
                tone: .error
            )
        case "sleep_guard_failed":
            return NoticeBanner(
                text: prefs.t("合盖保持唤醒失效 · 已暂停放电并恢复供电", "Keep Awake Closed failed · Discharging paused"),
                tone: .error
            )
        case "external_sleep_restored":
            return NoticeBanner(
                text: prefs.t("外部恢复休眠设置 · 已暂停放电并恢复供电", "External tool restored system sleep · Discharging paused"),
                tone: .warning
            )
        case "corrupt_runtime_state_safe_restore":
            return NoticeBanner(
                text: prefs.t("运行状态文件损坏 · 已重置为系统默认充电", "Corrupt runtime state · Reset to default charging"),
                tone: .warning
            )
        case "corrupt_handoff_safe_restore":
            return NoticeBanner(
                text: prefs.t("状态交接文件损坏 · 已安全恢复供电", "Corrupt handoff state · Charging restored safely"),
                tone: .warning
            )
        default:
            return nil
        }
    }

    private func inModeCycleOrOffBanner(_ st: PowerStatus) -> NoticeBanner? {
        if st.displayControlMode == .off {
            return NoticeBanner(
                text: prefs.t("控电已停用 · 系统默认充电", "Control off · System default charging"),
                tone: .info
            )
        }
        guard st.controlMode == .managed else { return nil }
        switch st.cyclePhase {
        case .recharging:
            if st.cycleTransition == "hit_floor" || st.autoRestoredReason == "low_battery_floor" {
                let floorPct = st.autoRestoredAtPercent ?? st.minBatteryPercent
                let text: String
                if st.isPhysicallyPluggedInHint && st.isEffectivelyCharging {
                    text = prefs.t(
                        "区间循环中 · 触达 \(floorPct)% 下限，正在回充至 \(st.maxBatteryPercent)%",
                        "Cycling · Hit \(floorPct)% floor, recharging to \(st.maxBatteryPercent)%"
                    )
                } else if st.isPhysicallyPluggedInHint {
                    text = prefs.t(
                        "区间循环中 · 触达 \(floorPct)% 下限，待回充至 \(st.maxBatteryPercent)%",
                        "Cycling · Hit \(floorPct)% floor, waiting to recharge to \(st.maxBatteryPercent)%"
                    )
                } else {
                    text = prefs.t(
                        "区间循环中 · 触达 \(floorPct)% 下限（未插电，插电后将回充至 \(st.maxBatteryPercent)%）",
                        "Cycling · Hit \(floorPct)% floor (unplugged, will recharge to \(st.maxBatteryPercent)% on AC)"
                    )
                }
                return NoticeBanner(text: text, tone: .info)
            }
            if st.autoRestoredReason == "cold_boot_low_margin" {
                return NoticeBanner(
                    text: prefs.t(
                        "区间循环中 · 重启后接近下限，正在回充至 \(st.maxBatteryPercent)%",
                        "Cycling · Near floor after reboot, recharging to \(st.maxBatteryPercent)%"
                    ),
                    tone: .info
                )
            }
            return nil
        case .discharging:
            if st.cycleTransition == "hit_ceiling" {
                return NoticeBanner(
                    text: prefs.t(
                        "区间循环中 · 达到 \(st.maxBatteryPercent)% 上限，正在放电至 \(st.minBatteryPercent)%",
                        "Cycling · Reached \(st.maxBatteryPercent)% ceiling, discharging to \(st.minBatteryPercent)%"
                    ),
                    tone: .info
                )
            }
            return nil
        case .holding, .idle:
            return nil
        }
    }
}
