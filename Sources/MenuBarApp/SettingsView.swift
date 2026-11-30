import IPCProtocol
import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: MonitorViewModel
    @ObservedObject var ui: PanelUIState
    @ObservedObject var prefs: AppPreferences

    private var theme: ThemePalette { prefs.palette }

    var body: some View {
        VStack(spacing: 9) {
            VStack(spacing: 0) {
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
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(spacing: 0) {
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
                settingRow(
                    id: "set-clamshell",
                    title: prefs.t("合盖保持唤醒", "Keep Awake Closed"),
                    hint: prefs.t(
                        "\(sleepDetail.map { "\($0)。" } ?? "")右侧开关控制是否由 MacDischarge 在阻断供电期间自动托管防休眠，恢复供电后自动还原（不覆盖外部常驻设置）",
                        "\(sleepDetail.map { "\($0). " } ?? "")Toggle controls whether MacDischarge auto-manages sleep prevention while AC input is blocked without clobbering external settings"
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
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            softwareUpdateCard

            if let notice = vm.inlineNotice {
                NoticeBannerView(notice: notice, theme: theme)
            }
        }
        .onAppear {
            vm.checkForUpdatesIfDue()
        }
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
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(theme.fg)
                .lineLimit(1)

            Spacer(minLength: 8)

            ZStack(alignment: .leading) {
                GeometryReader { geo in
                    let count = max(1, options.count)
                    let segW = max(0, geo.size.width / CGFloat(count))
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(theme.segmentActiveBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .stroke(theme.subtleBorder, lineWidth: 0.75)
                        )
                        .shadow(color: theme.isDark ? Color.clear : Color.black.opacity(0.08), radius: 1.5, x: 0, y: 0.5)
                        .frame(width: segW, height: 22)
                        .offset(x: CGFloat(selectedIndex) * segW)
                        .animation(slideAnim, value: selectedIndex)
                }
                .frame(height: 22)
                .allowsHitTesting(false)

                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, opt in
                        let isSelected = (opt.value == selection)
                        SurfaceButton(
                            id: "\(rowId)-\(idx)",
                            ui: ui,
                            cornerRadius: 5.5,
                            normalFill: theme.hitGhost,
                            hoverFill: isSelected ? theme.hitGhost : theme.hoverTint,
                            pressedFill: isSelected ? theme.hitGhost : theme.pressedTint,
                            border: Color.clear,
                            pressScale: 0.98,
                            action: { onSelect(opt.value) }
                        ) {
                            Text(opt.label)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? theme.fg : theme.muted)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 22)
                        }
                    }
                }
            }
            .padding(2)
            .frame(width: 152, height: 26)
            .background(theme.segmentTrack)
            .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).stroke(theme.line2, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
        }
        .padding(.horizontal, 11)
        .frame(height: 38)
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
        return HStack(spacing: 4) {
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
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.fg)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let (bLabel, bFg, bBg) = badge {
                        Text(bLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(bFg)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(bBg))
                    }

                    ZStack(alignment: isOn ? .trailing : .leading) {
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
                .padding(.leading, 11)
                .padding(.trailing, 6)
                .frame(height: 38)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            InfoHintIcon(id: "hint-\(id)", text: hint, theme: theme, ui: ui)
                .padding(.trailing, 8)
        }
    }

    private var softwareUpdateCard: some View {
        let subtitle: String
        let subtitleColor: Color
        let isCheckingOrInstalling: Bool
        let upgradeInfo: ReleaseInfo?

        switch vm.updateState {
        case .idle:
            subtitle = prefs.t("仅在打开设置或手动点击时检查更新", "Checks GitHub Releases on demand")
            subtitleColor = theme.muted
            isCheckingOrInstalling = false
            upgradeInfo = nil
        case .checking:
            subtitle = prefs.t("正在检查 GitHub Releases…", "Checking GitHub Releases…")
            subtitleColor = theme.muted
            isCheckingOrInstalling = true
            upgradeInfo = nil
        case .upToDate:
            subtitle = prefs.t("已是最新版本", "Up to date")
            subtitleColor = theme.green
            isCheckingOrInstalling = false
            upgradeInfo = nil
        case .noPublishedRelease:
            subtitle = prefs.t("暂未发布公开版本", "No public release yet")
            subtitleColor = theme.muted
            isCheckingOrInstalling = false
            upgradeInfo = nil
        case .updateAvailable(let info):
            subtitle = prefs.t(
                "发现 \(info.tagName) · sha256:\(info.expectedSHA256.prefix(8))",
                "\(info.tagName) available · sha256:\(info.expectedSHA256.prefix(8))"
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

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(prefs.t("软件更新", "Software Update"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme.fg)
                        .lineLimit(1)

                    Text("v\(BuildVersion.version)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundColor(theme.muted)
                }

                Text(subtitle)
                    .font(.system(size: 12, weight: .regular).monospacedDigit())
                    .foregroundColor(subtitleColor)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            if let info = upgradeInfo, case .updateAvailable = vm.updateState {
                SurfaceButton(
                    id: "set-upgrade-install",
                    ui: ui,
                    cornerRadius: 6,
                    normalFill: theme.accentSoft,
                    hoverFill: theme.accentSoft.opacity(0.82),
                    border: theme.accent.opacity(0.45),
                    hoverBorder: theme.accent.opacity(0.75),
                    disabled: isCheckingOrInstalling,
                    action: { vm.installAvailableUpdate() }
                ) {
                    Text(prefs.t("立即升级…", "Upgrade…"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(theme.accent)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                }
                .help(prefs.t("校验 SHA-256 与归档安全后安装 \(info.tagName)", "Verify SHA-256 & tar safety before installing \(info.tagName)"))
            } else {
                SurfaceButton(
                    id: "set-upgrade-check",
                    ui: ui,
                    cornerRadius: 6,
                    normalFill: theme.pill,
                    hoverFill: theme.pillHover,
                    border: theme.subtleBorder,
                    hoverBorder: theme.subtleHoverBorder,
                    disabled: isCheckingOrInstalling,
                    action: { vm.checkForUpdates(userInitiated: true) }
                ) {
                    Text(isCheckingOrInstalling
                        ? prefs.t("检查中…", "Checking…")
                        : prefs.t("检查更新", "Check"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(theme.fg2)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(theme.card)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
