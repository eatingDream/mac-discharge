import IPCProtocol
import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: MonitorViewModel
    @ObservedObject var ui: PanelUIState
    @ObservedObject var rangeCtl: RangeCtl
    @ObservedObject var prefs: AppPreferences

    private var theme: ThemePalette { prefs.palette }

    var body: some View {
        VStack(spacing: 5.5) {
            chargeThresholdsCard
            batteryHealthCard
            behaviorTogglesCard
            preferencesCard
            softwareUpdateCard

            if let notice = vm.inlineNotice {
                NoticeBannerView(notice: notice, theme: theme)
            }
        }
        .onAppear {
            vm.checkForUpdatesIfDue()
        }
    }

    private var chargeThresholdsCard: some View {
        let st = vm.status
        let hasStatus = (st != nil)
        let minPct = max(AppConstants.minAllowedBatteryPercent, min(80, st?.minBatteryPercent ?? AppConstants.defaultMinBatteryPercent))
        let maxPct = max(30, min(100, st?.maxBatteryPercent ?? AppConstants.defaultMaxBatteryPercent))
        let normalMax = max(50, min(100, st?.normalMaxBatteryPercent ?? AppConstants.defaultNormalMaxBatteryPercent))
        let maxAllowedMin = min(80, maxPct - 20)
        let minAllowedMax = max(30, minPct + 20)
        let expInst = (st?.apiVersion ?? 0) >= 2 ? st?.instanceId : nil
        let expRev = (st?.apiVersion ?? 0) >= 2 ? st?.stateRev : nil
        let cardShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            Text(prefs.t("充放电阈值", "Charge Thresholds"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(theme.fg)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)

            Rectangle().fill(theme.line2).frame(height: 1)

            HStack(spacing: 0) {
                boundStepperCell(
                    id: "step-min",
                    label: prefs.t("保护下限", "Min Floor"),
                    value: minPct,
                    low: AppConstants.minAllowedBatteryPercent,
                    high: maxAllowedMin,
                    enabled: hasStatus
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
                    high: 100,
                    enabled: hasStatus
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
                    high: 100,
                    enabled: hasStatus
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

            Text(prefs.t(
                "上下限间隔需 ≥ 20%（下限 10–80%，上限 30–100%）",
                "Requires Max − Min ≥ 20% (10–80% floor, 30–100% target)"
            ))
            .font(.system(size: 10.5, weight: .regular))
            .foregroundColor(theme.faint)
            .lineLimit(1)
            .minimumScaleFactor(0.86)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
        }
        .background(theme.card)
        .overlay(cardShape.stroke(theme.line, lineWidth: 1))
        .clipShape(cardShape)
    }

    private func boundStepperCell(
        id: String,
        label: String,
        value: Int,
        low: Int,
        high: Int,
        enabled: Bool,
        onStep: @escaping (Int) -> Void
    ) -> some View {
        let canDec = enabled && !vm.isBusy && value > low
        let canInc = enabled && !vm.isBusy && value < high

        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(theme.muted)
                .lineLimit(1)

            HStack(spacing: 2) {
                SurfaceButton(
                    id: "\(id)-dec",
                    ui: ui,
                    cornerRadius: 4.5,
                    normalFill: theme.pill,
                    hoverFill: theme.pillHover,
                    border: theme.subtleBorder,
                    hoverBorder: theme.subtleHoverBorder,
                    disabled: !canDec,
                    action: { onStep(max(low, value - 5)) }
                ) {
                    Text("−")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.fg2)
                        .frame(width: 20, height: 20)
                }

                Spacer(minLength: 1)

                Text("\(value)%")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(theme.fg)
                    .lineLimit(1)

                Spacer(minLength: 1)

                SurfaceButton(
                    id: "\(id)-inc",
                    ui: ui,
                    cornerRadius: 4.5,
                    normalFill: theme.pill,
                    hoverFill: theme.pillHover,
                    border: theme.subtleBorder,
                    hoverBorder: theme.subtleHoverBorder,
                    disabled: !canInc,
                    action: { onStep(min(high, value + 5)) }
                ) {
                    Text("+")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.fg2)
                        .frame(width: 20, height: 20)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var batteryHealthCard: some View {
        let st = vm.status
        let tipText = batteryHealthTooltip(st)
        let sysPctStr = st?.systemHealthPercent.map { "\($0)%" } ?? "—"
        let rawPctStr = st?.rawHealthPercent.map { String(format: "%.1f%%", $0) } ?? "—"
        let sysMahSub: String = {
            guard let nom = st?.nominalCapacityMAh, let design = st?.designCapacityMAh, nom > 0, design > 0 else {
                return "— mAh"
            }
            return "\(nom) / \(design) mAh"
        }()
        let rawMahSub: String = {
            guard let raw = st?.rawMaxCapacityMAh, let design = st?.designCapacityMAh, raw > 0, design > 0 else {
                return "— mAh"
            }
            return "\(raw) / \(design) mAh"
        }()
        let cardShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(prefs.t("电池健康度", "Battery Health"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(theme.fg)

                InfoHintIcon(
                    id: "hint-battery-health",
                    text: tipText,
                    theme: theme,
                    ui: ui
                )

                Spacer(minLength: 4)

                if let cycles = st?.cycleCount {
                    Text(prefs.t("\(cycles) 次循环", "\(cycles) cycles"))
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundColor(theme.muted)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)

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
        .overlay(cardShape.stroke(theme.line, lineWidth: 1))
        .clipShape(cardShape)
    }

    private func healthMetricCell(label: String, value: String, sub: String, tooltip: String) -> some View {
        VStack(alignment: .leading, spacing: 1.5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.muted)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(value)
                    .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                    .foregroundColor(theme.fg)
                    .lineLimit(1)
            }
            Text(sub)
                .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                .foregroundColor(theme.faint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .help(tooltip)
    }

    private func batteryHealthTooltip(_ st: PowerStatus?) -> String {
        let design = st?.designCapacityMAh.map { "\($0) mAh" } ?? "-- mAh"
        let nominal = st?.nominalCapacityMAh.map { "\($0) mAh" } ?? "-- mAh"
        let raw = st?.rawMaxCapacityMAh.map { "\($0) mAh" } ?? "-- mAh"
        return prefs.t(
            "系统健康度：标称满充容量 NominalChargeCapacity (\(nominal)) ÷ 设计容量 DesignCapacity (\(design))，与 macOS「系统设置 → 电池」口径一致（经系统平滑修正）。\n真实健康度：传感器实时满充容量 AppleRawMaxCapacity (\(raw)) ÷ 设计容量 (\(design))，随温度与充放校准小幅波动。\n注：数据仅供参考，最终健康度请以 Apple 官方检测为准。",
            "System Health: NominalChargeCapacity (\(nominal)) ÷ DesignCapacity (\(design)), matching macOS Battery Settings (system-smoothed).\nTrue Health: Live BMS AppleRawMaxCapacity (\(raw)) ÷ DesignCapacity (\(design)); fluctuates slightly with temperature and calibration.\nFor reference only — official Apple diagnostics govern battery service."
        )
    }

    private var behaviorTogglesCard: some View {
        let ipcLang = IPCLanguage.from(prefs.t("zh", "en"))
        let sleepState = vm.status?.clamshellSleepDisplayState ?? .offUnmanaged
        let sleepBadge = vm.status.map { st -> (String, Color, Color) in
            let label = st.localizedClamshellBadge(lang: ipcLang)
            switch sleepState {
            case .activeManaged:
                return (label, theme.green, theme.greenSoft)
            case .activeExternalManagedOn, .activeExternalUnmanaged:
                return (label, theme.accent, theme.accentSoft)
            case .standbyManaged:
                return (label, theme.amber, theme.amberSoft)
            case .offUnmanaged:
                return (label, theme.muted, theme.pill)
            }
        }
        let sleepDetail = vm.status?.localizedClamshellDetail(lang: ipcLang)
        let cardShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        return VStack(spacing: 0) {
            settingRow(
                id: "set-clamshell",
                title: prefs.t("合盖保持唤醒", "Keep Awake Closed"),
                hint: prefs.t(
                    "\(sleepDetail.map { "\($0)。" } ?? "")右侧开关控制是否由 MacDischarge 全天候托管合盖防休眠（插电、电池及各控电模式下均生效；不覆盖外部常驻设置，关闭或退出后自动还原）",
                    "\(sleepDetail.map { "\($0). " } ?? "")Toggle controls whether MacDischarge manages keep-awake closed 24/7 across AC, battery, and all power modes without clobbering external settings"
                ),
                badge: sleepBadge,
                isOn: vm.status?.clamshellKeepAwake ?? false,
                disabled: vm.isBusy || vm.status == nil
            ) { next in
                vm.setClamshell(next)
            }
            Rectangle().fill(theme.line2).frame(height: 1).padding(.horizontal, 10)
            settingRow(
                id: "set-launch-login",
                title: prefs.t("登录时启动", "Launch at Login"),
                hint: prefs.t(
                    "登录 macOS 时自动启动菜单栏电源状态面板",
                    "Automatically launch the menu bar power monitor when you log in"
                ),
                isOn: vm.launchAtLogin,
                disabled: false
            ) { next in
                vm.setLaunchAtLogin(next)
            }
        }
        .background(theme.card)
        .overlay(cardShape.stroke(theme.line, lineWidth: 1))
        .clipShape(cardShape)
    }

    private var preferencesCard: some View {
        let cardShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return VStack(spacing: 0) {
            preferenceSegmentRow(
                rowId: "set-appearance",
                title: prefs.t("外观", "Appearance"),
                options: [
                    (AppAppearance.system, prefs.t("自动", "Auto")),
                    (AppAppearance.light, prefs.t("浅色", "Light")),
                    (AppAppearance.dark, prefs.t("深色", "Dark"))
                ],
                selection: prefs.appearance
            ) { next in
                prefs.appearance = next
            }
            Rectangle().fill(theme.line2).frame(height: 1).padding(.horizontal, 10)
            preferenceSegmentRow(
                rowId: "set-language",
                title: prefs.t("语言", "Language"),
                options: [
                    (AppLanguage.system, prefs.t("自动", "Auto")),
                    (AppLanguage.zh, "中文"),
                    (AppLanguage.en, "EN")
                ],
                selection: prefs.language
            ) { next in
                prefs.language = next
            }
        }
        .background(theme.card)
        .overlay(cardShape.stroke(theme.line, lineWidth: 1))
        .clipShape(cardShape)
    }

    private func preferenceSegmentRow<T: Hashable>(
        rowId: String,
        title: String,
        options: [(value: T, label: String)],
        selection: T,
        onSelect: @escaping (T) -> Void
    ) -> some View {
        let reduceMotion = isReduceMotionEnabled
        let selectedIndex = options.firstIndex(where: { $0.value == selection }) ?? 0
        let slideAnim: Animation? = reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86)

        return HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(theme.fg)
                .lineLimit(1)

            Spacer(minLength: 6)

            ZStack(alignment: .leading) {
                GeometryReader { geo in
                    let count = max(1, options.count)
                    let segW = max(0, geo.size.width / CGFloat(count))
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(theme.segmentActiveBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(theme.subtleBorder, lineWidth: 0.75)
                        )
                        .shadow(color: theme.isDark ? Color.clear : Color.black.opacity(0.08), radius: 1.2, x: 0, y: 0.5)
                        .frame(width: segW, height: 20)
                        .offset(x: CGFloat(selectedIndex) * segW)
                        .animation(slideAnim, value: selectedIndex)
                }
                .frame(height: 20)
                .allowsHitTesting(false)

                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, opt in
                        let isSelected = (opt.value == selection)
                        SurfaceButton(
                            id: "\(rowId)-\(idx)",
                            ui: ui,
                            cornerRadius: 5,
                            normalFill: theme.hitGhost,
                            hoverFill: isSelected ? theme.hitGhost : theme.hoverTint,
                            pressedFill: isSelected ? theme.hitGhost : theme.pressedTint,
                            border: Color.clear,
                            pressScale: 0.98,
                            action: { onSelect(opt.value) }
                        ) {
                            Text(opt.label)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? theme.fg : theme.muted)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 20)
                        }
                    }
                }
            }
            .padding(2)
            .frame(width: 142, height: 24)
            .background(theme.segmentTrack)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(theme.line2, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .padding(.horizontal, 10)
        .frame(height: 31.5)
    }

    private func settingRow(
        id: String,
        title: String,
        hint: String,
        badge: (String, Color, Color)? = nil,
        isOn: Bool,
        disabled: Bool,
        onToggle: @escaping (Bool) -> Void
    ) -> some View {
        let reduceMotion = isReduceMotionEnabled
        return HStack(spacing: 3) {
            SurfaceButton(
                id: id,
                ui: ui,
                cornerRadius: 0,
                normalFill: theme.hitGhost,
                hoverFill: theme.rowHoverTint,
                pressedFill: theme.rowPressedTint,
                pressScale: 1.0,
                disabled: disabled,
                action: { onToggle(!isOn) }
            ) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(theme.fg)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let (bLabel, bFg, bBg) = badge {
                        Text(bLabel)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(bFg)
                            .lineLimit(1)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(bBg))
                    }

                    ZStack(alignment: isOn ? .trailing : .leading) {
                        Capsule()
                            .fill(isOn ? theme.green.opacity(theme.isDark ? 0.88 : 0.92) : theme.toggleTrackOff)
                            .frame(width: 26, height: 15)
                        Circle()
                            .fill(theme.toggleKnob)
                            .frame(width: 11, height: 11)
                            .padding(2)
                            .shadow(color: Color.black.opacity(0.22), radius: 0.8, y: 0.5)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isOn)
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(height: 31.5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            InfoHintIcon(id: "hint-\(id)", text: hint, theme: theme, ui: ui)
                .padding(.trailing, 7)
        }
    }

    private var softwareUpdateCard: some View {
        let subtitle: String
        let subtitleColor: Color
        let isCheckingOrInstalling: Bool
        let upgradeInfo: ReleaseInfo?
        let cardShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        switch vm.updateState {
        case .idle:
            subtitle = prefs.autoUpdateEnabled
                ? prefs.t("自动检查并更新", "Auto-checked")
                : prefs.t("按需检查更新", "On demand")
            subtitleColor = theme.muted
            isCheckingOrInstalling = false
            upgradeInfo = nil
        case .checking:
            subtitle = prefs.t("正在检查更新…", "Checking…")
            subtitleColor = theme.muted
            isCheckingOrInstalling = true
            upgradeInfo = nil
        case .upToDate:
            subtitle = prefs.t("已是最新版本", "Up to date")
            subtitleColor = theme.green
            isCheckingOrInstalling = false
            upgradeInfo = nil
        case .noPublishedRelease:
            subtitle = prefs.t("暂未发布公开版本", "No public release")
            subtitleColor = theme.muted
            isCheckingOrInstalling = false
            upgradeInfo = nil
        case .updateAvailable(let info):
            subtitle = prefs.t(
                "可升级至 \(info.tagName)",
                "\(info.tagName) available"
            )
            subtitleColor = theme.accent
            isCheckingOrInstalling = false
            upgradeInfo = info
        case .installing(let info):
            subtitle = prefs.t("正在升级至 \(info.tagName)…", "Upgrading to \(info.tagName)…")
            subtitleColor = theme.accent
            isCheckingOrInstalling = true
            upgradeInfo = info
        case .error(let msg):
            subtitle = msg
            subtitleColor = theme.red
            isCheckingOrInstalling = false
            upgradeInfo = nil
        }

        let buttonBusyTitle: String = {
            if case .installing = vm.updateState {
                return prefs.t("升级中…", "Upgrading…")
            }
            return prefs.t("检查中…", "Checking…")
        }()

        return VStack(spacing: 0) {
            settingRow(
                id: "set-auto-update",
                title: prefs.t("自动更新", "Auto Update"),
                hint: prefs.t(
                    "开启后在后台定期检查 GitHub Releases，发现新版后通过已授权守护进程静默校验归档与代码签名、完成原子升级并自动重启（无需重复输入管理员密码）",
                    "Periodically checks GitHub Releases in the background and installs signature-verified updates via the authorized daemon without password prompts"
                ),
                isOn: prefs.autoUpdateEnabled,
                disabled: false
            ) { next in
                prefs.autoUpdateEnabled = next
            }

            Rectangle().fill(theme.line2).frame(height: 1).padding(.horizontal, 10)

            HStack(spacing: 6) {
                Text("v\(BuildVersion.version)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundColor(theme.fg2)
                    .lineLimit(1)

                Text("·")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(theme.faint)

                Text(subtitle)
                    .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                    .foregroundColor(subtitleColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let info = upgradeInfo, case .updateAvailable = vm.updateState {
                    SurfaceButton(
                        id: "set-upgrade-install",
                        ui: ui,
                        cornerRadius: 5.5,
                        normalFill: theme.accentSoft,
                        hoverFill: theme.accentSoft.opacity(0.82),
                        border: theme.accent.opacity(0.45),
                        hoverBorder: theme.accent.opacity(0.75),
                        disabled: isCheckingOrInstalling,
                        action: { vm.installAvailableUpdate() }
                    ) {
                        Text(prefs.t("立即升级", "Upgrade"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(theme.accent)
                            .padding(.horizontal, 8)
                            .frame(height: 21)
                    }
                    .help(prefs.t("校验签名与归档安全后安装 \(info.tagName)", "Verify signature and archive safety before installing \(info.tagName)"))
                } else {
                    SurfaceButton(
                        id: "set-upgrade-check",
                        ui: ui,
                        cornerRadius: 5.5,
                        normalFill: theme.pill,
                        hoverFill: theme.pillHover,
                        border: theme.subtleBorder,
                        hoverBorder: theme.subtleHoverBorder,
                        disabled: isCheckingOrInstalling,
                        action: { vm.checkForUpdates(userInitiated: true) }
                    ) {
                        Text(isCheckingOrInstalling
                            ? buttonBusyTitle
                            : prefs.t("检查更新", "Check"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(theme.fg2)
                            .padding(.horizontal, 8)
                            .frame(height: 21)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 31.5)
        }
        .background(theme.card)
        .overlay(cardShape.stroke(theme.line, lineWidth: 1))
        .clipShape(cardShape)
    }
}
