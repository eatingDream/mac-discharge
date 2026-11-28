import IPCProtocol
import SwiftUI

struct StatusDisplayBadge {
    let label: String
    let color: Color
    let softBg: Color
}

func resolveStatusBadge(_ status: PowerStatus?, theme: ThemePalette, lang: ResolvedLanguage) -> StatusDisplayBadge {
    guard let st = status else {
        return StatusDisplayBadge(label: L10n.t(lang, "未连接", "Offline"), color: theme.amber, softBg: theme.amberSoft)
    }
    if st.pendingRestore {
        return StatusDisplayBadge(label: L10n.t(lang, "恢复中", "Restoring"), color: theme.amber, softBg: theme.amberSoft)
    }
    if st.batteryPercent < 0 {
        return StatusDisplayBadge(label: L10n.t(lang, "状态待确认", "Pending"), color: theme.amber, softBg: theme.amberSoft)
    }

    let plugged = st.isPhysicallyPluggedInHint

    switch st.controlMode {
    case .normal:
        if st.normalCeilingActive {
            if st.chargeInhibited {
                return StatusDisplayBadge(label: L10n.t(lang, "已停充 · \(st.normalMaxBatteryPercent)%", "Holding \(st.normalMaxBatteryPercent)%"), color: theme.green, softBg: theme.greenSoft)
            }
            if st.adapterBlocked {
                return StatusDisplayBadge(label: L10n.t(lang, "限充维持 \(st.normalMaxBatteryPercent)%", "Cap Hold \(st.normalMaxBatteryPercent)%"), color: theme.amber, softBg: theme.amberSoft)
            }
        }
        if plugged {
            if st.isCharging {
                return StatusDisplayBadge(label: L10n.t(lang, "充电中", "Charging"), color: theme.green, softBg: theme.greenSoft)
            }
            return StatusDisplayBadge(label: L10n.t(lang, "已插电", "Plugged In"), color: theme.fg2, softBg: theme.pill)
        }
        return StatusDisplayBadge(label: L10n.t(lang, "电池供电", "On Battery"), color: theme.fg2, softBg: theme.pill)

    case .managed:
        switch st.cyclePhase {
        case .discharging:
            if plugged {
                if st.adapterBlocked {
                    return StatusDisplayBadge(label: L10n.t(lang, "已阻断", "Blocking"), color: theme.red, softBg: theme.redSoft)
                }
                return StatusDisplayBadge(label: L10n.t(lang, "阻断待确认", "Verifying"), color: theme.amber, softBg: theme.amberSoft)
            }
            return StatusDisplayBadge(label: L10n.t(lang, "未插电 · 阻断待命", "Unplugged · Standby"), color: theme.red, softBg: theme.redSoft)

        case .recharging:
            if plugged {
                if st.isCharging {
                    return StatusDisplayBadge(label: L10n.t(lang, "回充中 → \(st.maxBatteryPercent)%", "Charging → \(st.maxBatteryPercent)%"), color: theme.accent, softBg: theme.accentSoft)
                }
                return StatusDisplayBadge(label: L10n.t(lang, "已插电 · 待充至 \(st.maxBatteryPercent)%", "Wait → \(st.maxBatteryPercent)%"), color: theme.accent, softBg: theme.accentSoft)
            }
            return StatusDisplayBadge(label: L10n.t(lang, "未插电 · 待充至 \(st.maxBatteryPercent)%", "Unplugged → \(st.maxBatteryPercent)%"), color: theme.accent, softBg: theme.accentSoft)

        case .holding:
            if st.maxBatteryPercent >= 100 {
                if plugged {
                    if st.batteryPercent >= 100 {
                        return StatusDisplayBadge(label: L10n.t(lang, "已充满 100%", "Full 100%"), color: theme.green, softBg: theme.greenSoft)
                    }
                    return StatusDisplayBadge(label: L10n.t(lang, "已插电 · 目标 100%", "Plugged · 100%"), color: theme.green, softBg: theme.greenSoft)
                }
                return StatusDisplayBadge(label: L10n.t(lang, "电池供电 · 目标 100%", "Battery · 100%"), color: theme.fg2, softBg: theme.pill)
            } else {
                if plugged {
                    if st.chargeInhibited {
                        return StatusDisplayBadge(label: L10n.t(lang, "已停充 · \(st.maxBatteryPercent)%", "Holding \(st.maxBatteryPercent)%"), color: theme.green, softBg: theme.greenSoft)
                    }
                    return StatusDisplayBadge(label: L10n.t(lang, "目标 \(st.maxBatteryPercent)%", "Target \(st.maxBatteryPercent)%"), color: theme.green, softBg: theme.greenSoft)
                }
                return StatusDisplayBadge(label: L10n.t(lang, "电池供电 · 目标 \(st.maxBatteryPercent)%", "Battery · \(st.maxBatteryPercent)%"), color: theme.fg2, softBg: theme.pill)
            }

        case .idle:
            if plugged {
                return st.isCharging
                    ? StatusDisplayBadge(label: L10n.t(lang, "充电中", "Charging"), color: theme.green, softBg: theme.greenSoft)
                    : StatusDisplayBadge(label: L10n.t(lang, "已插电", "Plugged In"), color: theme.fg2, softBg: theme.pill)
            }
            return StatusDisplayBadge(label: L10n.t(lang, "电池供电", "On Battery"), color: theme.fg2, softBg: theme.pill)
        }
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
                .font(.system(size: 11, weight: .regular).monospacedDigit())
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

    private let panelWidth: CGFloat = 324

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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(theme.fg)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: headerSymbol)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(headerSymbolColor)
                        .frame(width: 22, height: 22)
                        .background(headerSymbolBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: headerSymbol)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: vm.status?.controlMode)

                    Text("MacDischarge")
                        .font(.system(size: 13, weight: .semibold))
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
                return st.isCharging ? "bolt.fill" : "arrow.triangle.2.circlepath"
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
        if st.isCharging { return "bolt.fill" }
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
            guard let st = vm.status, let reason = st.autoRestoredReason else { return "" }
            let pct = st.autoRestoredAtPercent ?? st.minBatteryPercent
            switch reason {
            case "low_battery_floor":
                return st.controlMode == .managed && st.cyclePhase == .recharging
                    ? prefs.t("已于 \(pct)% 触发保护，回充至 \(st.maxBatteryPercent)%", "Low-battery floor triggered at \(pct)%, recharging to \(st.maxBatteryPercent)%")
                    : prefs.t("已于 \(pct)% 触发保护，已自动恢复充电", "Low-battery floor triggered at \(pct)%, charging restored")
            case "cold_boot_low_margin":
                return prefs.t("重启电量接近下限，已保护性转入回充至 \(st.maxBatteryPercent)%", "Near floor after reboot, safely recharging to \(st.maxBatteryPercent)%")
            case "thermal_safety":
                return prefs.t("过温保护已触发，已安全恢复供电", "Thermal safety cutoff triggered; charging restored")
            case "external_sleep_restored":
                return prefs.t("外部恢复休眠设置，已安全恢复充电", "External tool restored system sleep; charging restored")
            default:
                return ""
            }
        }()

        return HStack(spacing: 5) {
            Circle().fill(badge.color).frame(width: 5.5, height: 5.5)
            Text(badge.label)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundColor(badge.color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(badge.softBg)
        .clipShape(Capsule())
        .help(badgeHelp)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: badge.label)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: vm.status?.controlMode)
    }

    private var monitorContent: some View {
        VStack(spacing: 9) {
            if let st = vm.status {
                kpiAndBatteryCard(st)
                modeControlCard(st)
                livePowerChartCard(st)

                if let notice = vm.inlineNotice {
                    NoticeBannerView(notice: notice, theme: theme)
                } else if let sgErr = st.sleepGuardError {
                    let safeErr = localizedErrorMessage(code: nil, fallback: sgErr, lang: prefs.ipcLang)
                    NoticeBannerView(notice: NoticeBanner(text: safeErr, tone: .error), theme: theme)
                } else if let reason = st.autoRestoredReason, let banner = autoRestoreBanner(reason) {
                    NoticeBannerView(notice: banner, theme: theme)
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
        let battStateSub = st.batteryWatts <= -0.05
            ? prefs.t("电池放电", "Discharging")
            : (st.batteryWatts >= 0.05 ? prefs.t("电池充电", "Charging") : prefs.t("电池静置", "Idle"))
        let battSub = st.batteryTempC.map { String(format: "%@ · %.1f°C", battStateSub, $0) } ?? battStateSub

        let plugged = st.isPhysicallyPluggedInHint
        let wallText = plugged ? String(format: "%.1fW", st.adapterWatts) : "0W"
        let wallSub = plugged
            ? (st.adapterRatedWatts > 0 ? prefs.t("\(st.adapterRatedWatts)W 握手", "\(st.adapterRatedWatts)W Rated") : prefs.t("电源已插", "Plugged In"))
            : prefs.t("未插电源", "Unplugged")

        let loadText = String(format: "%.1fW", st.systemLoadWatts)
        let loadSub: String = {
            if st.adapterBlocked { return st.controlMode == .normal ? prefs.t("限充维持", "Cap Hold") : prefs.t("阻断生效", "Blocking") }
            if !plugged { return prefs.t("电池供电", "On Battery") }
            if st.chargeInhibited { return prefs.t("直通停充", "Passthrough") }
            return prefs.t("直通供电", "AC Direct")
        }()

        let protocolLabel = L10n.adapterProtocol(st.adapterProtocol, lang: lang)
        let handshakeSpec = formatHandshakeSpec(st)

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                kpiCell(title: prefs.t("电池功率", "Battery"), value: battText, valueColor: battColor, sub: battSub)
                Rectangle().fill(theme.line2).frame(width: 1)
                kpiCell(title: prefs.t("外接输入", "Adapter"), value: wallText, valueColor: theme.fg, sub: wallSub)
                Rectangle().fill(theme.line2).frame(width: 1)
                kpiCell(title: prefs.t("整机功耗", "System"), value: loadText, valueColor: theme.fg, sub: loadSub)
            }
            .frame(height: 68)

            if plugged {
                Rectangle().fill(theme.line2).frame(height: 1)
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.horizontal.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(theme.accent)
                        Text(protocolLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                    Spacer(minLength: 4)

                    if !handshakeSpec.isEmpty {
                        Text(prefs.t("握手 \(handshakeSpec)", "PD \(handshakeSpec)"))
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundColor(theme.fg2)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }

            Rectangle().fill(theme.line2).frame(height: 1)

            BatteryRangeBarView(status: st, vm: vm, ui: ui, rangeCtl: rangeCtl, prefs: prefs)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func kpiCell(title: String, value: String, valueColor: Color, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(theme.muted)
            Text(value)
                .font(.system(size: 17, weight: .bold).monospacedDigit())
                .foregroundColor(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
            Text(sub)
                .font(.system(size: 10, weight: .regular).monospacedDigit())
                .foregroundColor(theme.faint)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func modeControlCard(_ st: PowerStatus) -> some View {
        let managedActive = st.controlMode == .managed
        let normalActive = st.controlMode == .normal

        let (managedFg, managedSoftBg, managedIcon): (Color, Color, String) = {
            switch st.cyclePhase {
            case .discharging:
                return (theme.red, theme.redSoft, "bolt.slash.fill")
            case .recharging:
                return (theme.accent, theme.accentSoft, "arrow.triangle.2.circlepath")
            case .holding:
                return (
                    theme.green,
                    theme.greenSoft,
                    st.chargeInhibited ? "pause.circle.fill" : "checkmark.circle.fill"
                )
            case .idle:
                return (theme.red, theme.redSoft, "bolt.slash.fill")
            }
        }()

        let reduceMotion = isReduceMotionEnabled
        let slideAnim: Animation? = reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)
        let activeFill = managedActive ? managedSoftBg : theme.greenSoft
        let activeStroke = (managedActive ? managedFg : theme.green).opacity(theme.isDark ? 0.48 : 0.42)

        return ZStack(alignment: .leading) {
            GeometryReader { geo in
                let gap: CGFloat = 6
                let segW = max(0, (geo.size.width - gap) / 2.0)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(activeFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(activeStroke, lineWidth: 1)
                    )
                    .frame(width: segW, height: 32)
                    .offset(x: managedActive ? 0 : (segW + gap))
                    .animation(slideAnim, value: managedActive)
                    .animation(slideAnim, value: st.cyclePhase)
            }
            .frame(height: 32)
            .allowsHitTesting(false)

            HStack(spacing: 6) {
                modeButton(
                    id: "mode-managed",
                    title: prefs.t("区间控制", "Range Control"),
                    icon: managedIcon,
                    active: managedActive,
                    fg: managedFg,
                    disabled: vm.isBusy || !st.adapterControlAvailable,
                    slideAnim: slideAnim
                ) {
                    if !managedActive { rangeCtl.cancelDrag() }
                    vm.setMode(.managed)
                }
                modeButton(
                    id: "mode-normal",
                    title: prefs.t("正常充电", "Normal Charge"),
                    icon: "bolt.fill",
                    active: normalActive,
                    fg: theme.green,
                    disabled: vm.isBusy || !st.adapterControlAvailable,
                    slideAnim: slideAnim
                ) {
                    if !normalActive { rangeCtl.cancelDrag() }
                    vm.setMode(.normal)
                }
            }
        }
        .padding(6)
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func modeButton(
        id: String,
        title: String,
        icon: String,
        active: Bool,
        fg: Color,
        disabled: Bool,
        slideAnim: Animation?,
        action: @escaping () -> Void
    ) -> some View {
        SurfaceButton(
            id: id,
            ui: ui,
            cornerRadius: 8,
            normalFill: theme.hitGhost,
            hoverFill: active ? theme.hitGhost : theme.hoverTint,
            pressedFill: active ? theme.hitGhost : theme.pressedTint,
            border: Color.clear,
            hoverBorder: active ? Color.clear : theme.subtleBorder,
            disabled: disabled,
            action: action
        ) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(active ? fg : theme.fg2)
            .animation(slideAnim, value: active)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
        }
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
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.muted)
                Spacer()
                if let hText = hoverSummary {
                    Text(hText)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(theme.fg)
                } else {
                    HStack(spacing: 10) {
                        legendDot(color: theme.red, text: prefs.t("放电", "Drain"))
                        legendDot(color: theme.green, text: prefs.t("充电", "Charge"))
                    }
                }
            }

            HStack(alignment: .bottom, spacing: 6) {
                VStack(alignment: .trailing) {
                    Text(peakLabel)
                    Spacer()
                    Text(midLabel)
                    Spacer()
                    Text("0W")
                }
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundColor(theme.faint)
                .frame(width: 26, height: 58)

                ZStack(alignment: .bottomLeading) {
                    VStack {
                        dashedLine
                        Spacer()
                        dashedLine
                        Spacer()
                        dashedLine
                    }
                    .frame(height: 58)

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
                                    .frame(height: max(3.0, CGFloat(ratio) * 56.0))
                            }
                            .frame(maxWidth: .infinity, maxHeight: 58)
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
                    .frame(height: 58, alignment: .bottom)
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
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(text).font(.system(size: 10)).foregroundColor(theme.faint)
        }
    }

    private var offlineCard: some View {
        VStack(spacing: 9) {
            Text(prefs.t("后台守护服务未运行", "Daemon Service Not Running"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(theme.amber)
            Text(prefs.t("请执行 sudo ./scripts/install.sh 启动后台服务", "Run sudo ./scripts/install.sh to start the daemon"))
                .font(.system(size: 11))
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
        let boxWidth: CGFloat = 224
        let placeBelow = tip.anchor.minY < 80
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
            .font(.system(size: 10.5, weight: .regular))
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
                            .font(.system(size: 12, weight: .medium))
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
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(theme.muted)
                            Text(prefs.t("返回", "Back"))
                                .font(.system(size: 11.5, weight: .medium))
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
                            .font(.system(size: 11.5, weight: .medium))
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
                        .font(.system(size: 11.5, weight: .medium))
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
                text: prefs.t("电量读数异常，已安全恢复充电", "Battery reading unavailable; charging restored safely"),
                tone: .error
            )
        case "thermal_safety":
            return NoticeBanner(
                text: prefs.t("触发过温保护（电池 >= 45°C、传感器异常或合盖高热），需降至 41°C 以下方可重新放电", "Thermal safety cutoff active (battery >= 45°C, sensor fault, or clamshell serious thermal state); cools to <= 41°C to resume"),
                tone: .error
            )
        case "sleep_guard_failed":
            return NoticeBanner(
                text: prefs.t("合盖防休眠失效，已安全恢复充电", "Clamshell sleep guard failed; charging restored safely"),
                tone: .error
            )
        case "external_sleep_restored":
            return NoticeBanner(
                text: prefs.t("检测到外部恢复系统休眠设置，已安全恢复正常充电", "External tool restored system sleep settings; charging restored safely"),
                tone: .warning
            )
        case "corrupt_runtime_state_safe_restore":
            return NoticeBanner(
                text: prefs.t("运行状态文件损坏，已安全重置为正常充电", "Corrupt runtime state; safely reset to Normal Charge"),
                tone: .warning
            )
        case "corrupt_handoff_safe_restore":
            return NoticeBanner(
                text: prefs.t("交接状态文件损坏，已安全恢复正常充电", "Corrupt handoff state; charging restored safely"),
                tone: .warning
            )
        default:
            return nil
        }
    }
}
