import Darwin
import Foundation
import IPCProtocol

@inline(__always)
private func t(_ lang: IPCLanguage, _ zh: String, _ en: String) -> String {
    lang == .zh ? zh : en
}

private func localizedAdapterProtocol(_ raw: String, lang: IPCLanguage) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        return t(lang, "外接电源", "AC Adapter")
    }
    if lang == .en {
        return trimmed
    }
    switch trimmed {
    case "Wireless":
        return "无线充电"
    case "USB":
        return "USB 供电"
    case "AC":
        return "交流电源"
    case "MagSafe / AC":
        return "MagSafe / 电源"
    default:
        return trimmed
    }
}

private func parseExplicitLangValue(_ raw: String) -> IPCLanguage?? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "auto", "system":
        return .some(nil)
    case "zh", "zh-cn", "zh_cn", "zh-hans":
        return .some(.zh)
    case "en", "en-us", "en_us":
        return .some(.en)
    default:
        return nil
    }
}

private func detectDefaultLang() -> IPCLanguage {
    let env = ProcessInfo.processInfo.environment
    if let rawEnv = env["MACDISCHARGE_LANG"], let parsed = parseExplicitLangValue(rawEnv), let explicit = parsed {
        return explicit
    }
    if let saved = UserDefaults(suiteName: AppConstants.launchAgentMenuBarLabel)?
        .string(forKey: "com.macdischarge.language"),
       let parsed = parseExplicitLangValue(saved),
       let explicit = parsed {
        return explicit
    }
    for key in ["LC_ALL", "LC_MESSAGES", "LANG"] {
        if let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !val.isEmpty,
           val.uppercased() != "C",
           val.uppercased() != "POSIX" {
            return val.lowercased().hasPrefix("zh") ? .zh : .en
        }
    }
    if let first = Locale.preferredLanguages.first?.lowercased(), first.hasPrefix("zh") {
        return .zh
    }
    return .en
}

private func extractLangFlag(from rawArgs: [String]) -> (lang: IPCLanguage, args: [String])? {
    let fallback = detectDefaultLang()
    var resolved = fallback
    var filtered: [String] = []
    var i = 0
    while i < rawArgs.count {
        let a = rawArgs[i]
        if a == "--lang" {
            guard i + 1 < rawArgs.count else {
                fputs(t(fallback, "错误: --lang 需要参数：auto、zh 或 en。\n", "Error: --lang requires a value: auto, zh, or en.\n"), stderr)
                return nil
            }
            let val = rawArgs[i + 1]
            guard let parsed = parseExplicitLangValue(val) else {
                fputs(t(fallback, "错误: 无效语言 '\(val)'（仅支持 auto、zh、en）。\n", "Error: invalid language '\(val)' (expected auto, zh, or en).\n"), stderr)
                return nil
            }
            resolved = parsed ?? fallback
            i += 2
            continue
        }
        if a.hasPrefix("--lang=") {
            let val = String(a.dropFirst("--lang=".count))
            guard let parsed = parseExplicitLangValue(val) else {
                fputs(t(fallback, "错误: 无效语言 '\(val)'（仅支持 auto、zh、en）。\n", "Error: invalid language '\(val)' (expected auto, zh, or en).\n"), stderr)
                return nil
            }
            resolved = parsed ?? fallback
            i += 1
            continue
        }
        filtered.append(a)
        i += 1
    }
    return (resolved, filtered)
}

private func printUsage(lang: IPCLanguage) {
    let text: String
    if lang == .zh {
        text = """
        mac-discharge — 插着电源也能精准控电或强制消耗 Mac 电池的小工具（纯用户态薄客户端）

        用法:
          mac-discharge status [--json] [--lang auto|zh|en]
              查看电源连接状态、当前电量、充放电功率、温度与区间策略

          mac-discharge mode <managed|normal> [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake [on|off]] [--json]
              切换「区间控制」或「正常充电」模式（已在区间控制下重复设置不会强制跳阶段）

          mac-discharge discharge [--json]
              在区间控制下立即阻断外电并开始放电（要求当前电量 > 保护下限）

          mac-discharge recharge [--json]
              在区间控制下立即恢复充电并回充至目标上限（要求当前电量 < 目标上限）

          mac-discharge on [--min <10-80>] [--max <30-100>] [--clamshell-keep-awake [on|off]] [--json]
              开启「插电也消耗电池」（阻断外部供电充入；区间需满足 max - min >= 20）

          mac-discharge off [--json]
              关闭阻断、区间停充与正常充电上限，立即恢复正常插电供电/充至 100%

          mac-discharge full-charge [--json]
              切回正常充电并临时允许满充至 100%（保留已保存的正常上限设定，切回 mode normal 可恢复上限）

          mac-discharge toggle [--json]
              原子切换开启 / 关闭状态

          mac-discharge config [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake <on|off>] [--json]
              修改电量区间 [min, max]（max - min >= 20）、正常充电上限（50~100%，100=不限）或合盖防休眠开关

          mac-discharge upgrade [--check] [--yes] [--json]
              检查 GitHub Releases 最新版本，或校验 SHA-256 与归档安全后提权升级

          mac-discharge version
              查看前台 CLI 与后台服务版本

        全局选项:
          --lang <auto|zh|en>    覆盖输出语言（也可通过 MACDISCHARGE_LANG 环境变量设置）
        """
    } else {
        text = """
        mac-discharge — Native macOS battery discharge & charge-limit CLI (unprivileged thin client)

        Usage:
          mac-discharge status [--json] [--lang auto|zh|en]
              Show power source, battery percentage, live wattage, temperature, and range policy

          mac-discharge mode <managed|normal> [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake [on|off]] [--json]
              Switch between Range Control (managed) and Normal Charge (normal) idempotently

          mac-discharge discharge [--json]
              Immediately block AC input and start discharging in Range Control (requires battery > min)

          mac-discharge recharge [--json]
              Immediately restore AC and recharge to the upper limit in Range Control (requires battery < max)

          mac-discharge on [--min <10-80>] [--max <30-100>] [--clamshell-keep-awake [on|off]] [--json]
              Enter Range Control and block AC input immediately (requires max - min >= 20)

          mac-discharge off [--json]
              Disable AC blocking, charge inhibit, and normal charge cap (allow charging to 100%)

          mac-discharge full-charge [--json]
              Switch to Normal mode and temporarily allow charging to 100% (preserves saved normal limit)

          mac-discharge toggle [--json]
              Atomically toggle Range Control on / off

          mac-discharge config [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake <on|off>] [--json]
              Update range [min, max] (gap >= 20), normal charge limit (50-100; 100 = no limit), or clamshell keep-awake

          mac-discharge upgrade [--check] [--yes] [--json]
              Check GitHub Releases or verify SHA-256 & tar safety and upgrade with sudo

          mac-discharge version
              Show CLI version and running daemon handshake info

        Global Options:
          --lang <auto|zh|en>    Override output language (also supports MACDISCHARGE_LANG env var)
        """
    }
    print(text)
}

private func formatWatts(_ watts: Double) -> String {
    return String(format: "%.1f W", watts)
}

private func parseBoolArg(_ raw: String) -> Bool? {
    switch raw.lowercased() {
    case "1", "true", "on", "yes": return true
    case "0", "false", "off", "no": return false
    default: return nil
    }
}

private func ceilingModeDisplay(_ mode: String, lang: IPCLanguage) -> String {
    switch mode {
    case "passthrough":
        return t(lang, "直通停充", "passthrough")
    case "cycle":
        return t(lang, "区间循环", "cycle")
    default:
        return t(lang, "充至100%", "full 100%")
    }
}

private func formatResponseError(_ resp: IPCResponse, defaultZh: String, defaultEn: String, lang: IPCLanguage) -> String {
    let fallback = resp.error ?? t(lang, defaultZh, defaultEn)
    return localizedErrorMessage(code: resp.errorCode, fallback: fallback, lang: lang)
}

private func formatCaughtError(_ error: Error, lang: IPCLanguage) -> String {
    if let ipcError = error as? IPCError {
        return ipcError.localizedMessage(lang: lang)
    }
    if let updaterError = error as? ReleaseUpdaterError {
        return updaterError.localizedMessage(lang: lang)
    }
    return localizedErrorMessage(code: nil, fallback: error.localizedDescription, lang: lang)
}

private func printStatusHuman(_ st: PowerStatus, lang: IPCLanguage) {
    let pluggedIn = st.isPhysicallyPluggedInHint

    let modeText: String
    if st.pendingRestore {
        modeText = t(lang, "恢复中 · 正在重试恢复正常充电（待硬件回读确认）", "Restoring · retrying AC restoration (awaiting hardware read-back)")
    } else if st.batteryPercent < 0 {
        modeText = t(lang, "状态待确认 · 无法读取可靠电池电量", "Pending · unable to read reliable battery percentage")
    } else if st.controlMode == .normal {
        if st.normalCeilingActive {
            if st.chargeInhibited {
                modeText = t(lang, "正常充电 · 已限充 \(st.normalMaxBatteryPercent)%（外电直通）", "Normal Charge · Holding \(st.normalMaxBatteryPercent)% (AC passthrough)")
            } else if st.adapterBlocked {
                modeText = t(lang, "正常充电 · 已限充 \(st.normalMaxBatteryPercent)%（电池维持）", "Normal Charge · Cap Hold \(st.normalMaxBatteryPercent)% (AC block)")
            } else {
                modeText = t(lang, "正常充电 · 已限充 \(st.normalMaxBatteryPercent)%", "Normal Charge · Capped at \(st.normalMaxBatteryPercent)%")
            }
        } else if pluggedIn {
            modeText = st.isCharging
                ? t(lang, "正常充电 · 充电中", "Normal Charge · Charging")
                : t(lang, "正常充电 · 已插电", "Normal Charge · Plugged In")
        } else {
            modeText = t(lang, "正常充电 · 电池供电", "Normal Charge · On Battery")
        }
    } else {
        switch st.cyclePhase {
        case .discharging:
            if pluggedIn {
                modeText = st.adapterBlocked
                    ? t(lang, "区间控制 · 已阻断", "Range Control · Blocking AC")
                    : t(lang, "区间控制 · 阻断待确认", "Range Control · Verifying Block")
            } else {
                modeText = t(lang, "区间控制 · 未插电（阻断待命）", "Range Control · Unplugged (Block Standby)")
            }
        case .recharging:
            if pluggedIn {
                modeText = st.isCharging
                    ? t(lang, "区间控制 · 回充中 → \(st.maxBatteryPercent)%", "Range Control · Recharging -> \(st.maxBatteryPercent)%")
                    : t(lang, "区间控制 · 已插电（待充至 \(st.maxBatteryPercent)%）", "Range Control · Plugged In (Waiting to \(st.maxBatteryPercent)%)")
            } else {
                modeText = t(lang, "区间控制 · 未插电（待充至 \(st.maxBatteryPercent)%）", "Range Control · Unplugged (Waiting to \(st.maxBatteryPercent)%)")
            }
        case .holding:
            if st.maxBatteryPercent >= 100 {
                if pluggedIn {
                    modeText = st.batteryPercent >= 100
                        ? t(lang, "区间控制 · 已充满 100%", "Range Control · Full 100%")
                        : t(lang, "区间控制 · 已插电（目标 100%）", "Range Control · Plugged In (Target 100%)")
                } else {
                    modeText = t(lang, "区间控制 · 电池供电（目标 100%）", "Range Control · On Battery (Target 100%)")
                }
            } else {
                if pluggedIn {
                    modeText = st.chargeInhibited
                        ? t(lang, "区间控制 · 停充维持 \(st.maxBatteryPercent)%", "Range Control · Holding \(st.maxBatteryPercent)%")
                        : t(lang, "区间控制 · 目标 \(st.maxBatteryPercent)%", "Range Control · Target \(st.maxBatteryPercent)%")
                } else {
                    modeText = t(lang, "区间控制 · 电池供电（目标 \(st.maxBatteryPercent)%）", "Range Control · On Battery (Target \(st.maxBatteryPercent)%)")
                }
            }
        case .idle:
            modeText = pluggedIn
                ? t(lang, "正常充电 · 已插电", "Normal Charge · Plugged In")
                : t(lang, "正常充电 · 电池供电", "Normal Charge · On Battery")
        }
    }

    let batteryFlow: String
    if st.batteryWatts < -0.1 {
        batteryFlow = t(lang, "放电中 \(formatWatts(st.batteryWatts))", "Discharging \(formatWatts(st.batteryWatts))")
    } else if st.batteryWatts > 0.1 {
        batteryFlow = t(lang, "充电中 +\(formatWatts(st.batteryWatts))", "Charging +\(formatWatts(st.batteryWatts))")
    } else {
        batteryFlow = t(lang, "静置 0.0 W", "Idle 0.0 W")
    }

    let plugStateText: String
    if pluggedIn {
        var details: [String] = []
        if !st.adapterProtocol.isEmpty {
            details.append(localizedAdapterProtocol(st.adapterProtocol, lang: lang))
        }
        if st.adapterVoltageMV > 0 && st.adapterCurrentMA > 0 {
            let vStr = st.adapterVoltageMV % 1000 == 0
                ? "\(st.adapterVoltageMV / 1000)V"
                : String(format: "%.1fV", Double(st.adapterVoltageMV) / 1000.0)
            let aVal = Double(st.adapterCurrentMA) / 1000.0
            let aStr = (st.adapterCurrentMA % 1000 == 0) ? String(format: "%.0fA", aVal)
                : ((st.adapterCurrentMA % 100 == 0) ? String(format: "%.1fA", aVal) : String(format: "%.2fA", aVal))
            let wSuffix = st.adapterRatedWatts > 0 ? " \(st.adapterRatedWatts)W" : ""
            details.append("\(vStr)×\(aStr)\(wSuffix)")
        } else if st.adapterRatedWatts > 0 {
            details.append(t(lang, "\(st.adapterRatedWatts)W 握手", "\(st.adapterRatedWatts)W Rated"))
        }
        if st.acPort > 0 {
            details.append(t(lang, "端口 \(st.acPort)", "Port \(st.acPort)"))
        }
        let detailSuffix = details.isEmpty ? "" : t(lang, "（\(details.joined(separator: " · "))）", " (\(details.joined(separator: " · ")))")
        if st.adapterBlocked {
            plugStateText = t(
                lang,
                "已插电源\(detailSuffix) · 已阻断充入（实际输入 \(formatWatts(st.adapterWatts))）",
                "Plugged In\(detailSuffix) · AC Blocked (actual input \(formatWatts(st.adapterWatts)))"
            )
        } else {
            plugStateText = t(
                lang,
                "已插电源\(detailSuffix) · 实际输入 \(formatWatts(st.adapterWatts))",
                "Plugged In\(detailSuffix) · actual input \(formatWatts(st.adapterWatts))"
            )
        }
    } else {
        plugStateText = t(lang, "未插电源", "Unplugged")
    }

    let clamshellText = st.clamshellKeepAwake
        ? (st.sleepGuardHeldByUs
            ? t(lang, "已开启（当前生效中）", "Enabled (currently active)")
            : t(lang, "已开启（阻断时生效）", "Enabled (active while blocking)"))
        : t(lang, "已关闭", "Disabled")
    let battStr = st.batteryPercent >= 0 ? "\(st.batteryPercent)%" : t(lang, "未知", "Unknown")
    let tempSuffix = st.batteryTempC.map { String(format: " | %.1f°C", $0) } ?? ""
    let modeLabel = ceilingModeDisplay(st.ceilingMode, lang: lang)
    let targetSuffix: String
    if st.controlMode == .managed {
        switch st.cyclePhase {
        case .recharging:
            targetSuffix = pluggedIn && st.isCharging
                ? t(lang, " · 回充中 → \(st.maxBatteryPercent)%", " · recharging -> \(st.maxBatteryPercent)%")
                : t(lang, " · 待充至 \(st.maxBatteryPercent)%", " · waiting to \(st.maxBatteryPercent)%")
        case .holding:
            targetSuffix = st.maxBatteryPercent >= 100
                ? t(lang, " · 充满后用外电", " · AC after full")
                : t(lang, " · 停充维持 \(st.maxBatteryPercent)%", " · holding \(st.maxBatteryPercent)%")
        case .discharging:
            targetSuffix = pluggedIn
                ? t(lang, " · 阻断放电中", " · discharging")
                : t(lang, " · 阻断待命", " · block standby")
        case .idle:
            targetSuffix = ""
        }
    } else {
        targetSuffix = ""
    }

    let normalCeilingText: String
    if st.normalMaxBatteryPercent >= 100 {
        normalCeilingText = t(lang, "不限（100%）", "No Limit (100%)")
    } else if st.normalCeilingEnabled {
        normalCeilingText = st.normalCeilingActive
            ? t(lang, "\(st.normalMaxBatteryPercent)%（已开启 · 限充维持）", "\(st.normalMaxBatteryPercent)% (enabled · active)")
            : t(lang, "\(st.normalMaxBatteryPercent)%（已开启）", "\(st.normalMaxBatteryPercent)% (enabled)")
    } else {
        normalCeilingText = t(lang, "\(st.normalMaxBatteryPercent)%（已暂停，当前允许满充至100%）", "\(st.normalMaxBatteryPercent)% (paused · allowing 100% full charge)")
    }

    print("\(t(lang, "状态", "State")): \(modeText)")
    print("\(t(lang, "电源连接", "Power")): \(plugStateText)")
    print("\(t(lang, "电池", "Battery")): \(battStr) | \(batteryFlow)\(tempSuffix)")
    if st.systemLoadWatts > 0.1 {
        print("\(t(lang, "整机功耗", "System Load")): \(formatWatts(st.systemLoadWatts))")
    }
    print(t(
        lang,
        "电量区间: [\(st.minBatteryPercent)% ~ \(st.maxBatteryPercent)%]（上限模式: \(modeLabel)\(targetSuffix)）",
        "Range: [\(st.minBatteryPercent)% ~ \(st.maxBatteryPercent)%] (ceiling: \(modeLabel)\(targetSuffix))"
    ))
    print("\(t(lang, "正常充电上限", "Normal Limit")): \(normalCeilingText)")
    print("\(t(lang, "合盖外接屏防休眠", "Clamshell Keep-Awake")): \(clamshellText)")
    if let sgErr = st.sleepGuardError {
        let safeErr = localizedErrorMessage(code: nil, fallback: sgErr, lang: lang)
        print("\(t(lang, "合盖护栏警告", "SleepGuard Warning")): \(safeErr)")
    }
    print(t(
        lang,
        "后台服务: 运行中 (api=v\(st.apiVersion), build=\(st.daemonBuildId), rev=\(st.stateRev))",
        "Daemon: running (api=v\(st.apiVersion), build=\(st.daemonBuildId), rev=\(st.stateRev))"
    ))
    if st.adapterControlAvailable {
        print(String(
            format: t(lang, "底层阻断键: %@ (当前值 0x%02x)", "AC Control Key: %@ (raw 0x%02x)"),
            st.adapterKey,
            st.adapterRawByte
        ))
    }
    if st.chargeInhibitAvailable {
        let inhState = st.chargeInhibited ? t(lang, "已停充", "inhibited") : t(lang, "允许充电", "charging allowed")
        print("\(t(lang, "停充硬件键", "Charge Inhibit Key")): \(st.chargeInhibitKey) (\(inhState))")
    }
    if let reason = st.autoRestoredReason {
        let pct = st.autoRestoredAtPercent.map { "\($0)%" } ?? t(lang, "保护线", "floor")
        let label = t(lang, "自动恢复记录", "Auto-Restore")
        switch reason {
        case "low_battery_floor":
            print("\(label): \(t(lang, "电量降至 \(pct) 时已自动恢复正常充电", "Restored charging automatically at \(pct)"))")
        case "cold_boot_low_margin":
            print("\(label): \(t(lang, "重启电量接近下限，已保护性转入回充", "Near floor after reboot; safely recharging"))")
        case "battery_unreadable":
            print("\(label): \(t(lang, "无法读取可靠电量，已安全恢复正常充电", "Battery reading unavailable; restored charging safely"))")
        case "thermal_safety":
            print("\(label): \(t(lang, "触发过温保护（电池 >= 45°C、传感器异常或合盖高热），已安全恢复供电", "Thermal safety cutoff triggered (battery >= 45°C, sensor fault, or clamshell serious thermal state); restored charging safely"))")
        case "sleep_guard_failed":
            print("\(label): \(t(lang, "合盖防休眠失效，已安全恢复正常充电", "Clamshell sleep guard failed; restored charging safely"))")
        case "external_sleep_restored":
            print("\(label): \(t(lang, "检测到外部恢复系统休眠设置，已安全恢复正常充电", "External tool restored system sleep settings; restored charging safely"))")
        case "corrupt_runtime_state_safe_restore":
            print("\(label): \(t(lang, "运行状态文件损坏，已安全重置为正常充电", "Corrupt runtime state; safely reset to Normal Charge"))")
        case "corrupt_handoff_safe_restore":
            print("\(label): \(t(lang, "交接状态文件损坏，已安全恢复正常充电", "Corrupt handoff state; restored charging safely"))")
        default:
            let safeReason = localizedErrorMessage(code: nil, fallback: reason, lang: lang)
            print("\(label): \(safeReason)")
        }
    }
}

private func printStatusJSON(_ st: PowerStatus) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(st), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

private struct ParsedOptions {
    var jsonOutput = false
    var minPercent: Int? = nil
    var maxPercent: Int? = nil
    var normalMaxPercent: Int? = nil
    var clamshellOpt: Bool? = nil
    var checkOnly = false
    var assumeYes = false
}

private func parseOptions(
    for cmd: String,
    args: [String],
    startIndex: Int = 1,
    allowJSON: Bool,
    allowRange: Bool,
    allowNormalMax: Bool = false,
    allowClamshell: Bool,
    requireClamshellValue: Bool,
    allowUpgradeFlags: Bool = false,
    lang: IPCLanguage
) -> ParsedOptions? {
    var opts = ParsedOptions()
    var i = startIndex
    while i < args.count {
        let a = args[i]
        switch a {
        case "--json":
            guard allowJSON else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 --json 参数。\n", "Error: '\(cmd)' does not accept --json.\n"), stderr)
                return nil
            }
            opts.jsonOutput = true
        case "--check":
            guard allowUpgradeFlags else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 --check 参数。\n", "Error: '\(cmd)' does not accept --check.\n"), stderr)
                return nil
            }
            opts.checkOnly = true
        case "--yes", "-y":
            guard allowUpgradeFlags else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 \(a) 参数。\n", "Error: '\(cmd)' does not accept '\(a)'.\n"), stderr)
                return nil
            }
            opts.assumeYes = true
        case "--min":
            guard allowRange else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 --min 参数。\n", "Error: '\(cmd)' does not accept --min.\n"), stderr)
                return nil
            }
            guard i + 1 < args.count, let v = Int(args[i + 1]) else {
                fputs(t(lang, "错误: --min 需要一个整数参数（10~80）。\n", "Error: --min requires an integer (10-80).\n"), stderr)
                return nil
            }
            guard (AppConstants.minAllowedBatteryPercent...80).contains(v) else {
                fputs(t(lang, "错误: --min 必须在 10~80 之间（收到 \(v)）。\n", "Error: --min must be between 10 and 80 (got \(v)).\n"), stderr)
                return nil
            }
            opts.minPercent = v
            i += 1
        case "--max":
            guard allowRange else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 --max 参数。\n", "Error: '\(cmd)' does not accept --max.\n"), stderr)
                return nil
            }
            guard i + 1 < args.count, let v = Int(args[i + 1]) else {
                fputs(t(lang, "错误: --max 需要一个整数参数（30~100）。\n", "Error: --max requires an integer (30-100).\n"), stderr)
                return nil
            }
            guard (30...100).contains(v) else {
                fputs(t(lang, "错误: --max 必须在 30~100 之间（收到 \(v)）。\n", "Error: --max must be between 30 and 100 (got \(v)).\n"), stderr)
                return nil
            }
            opts.maxPercent = v
            i += 1
        case "--normal-max":
            guard allowNormalMax else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 --normal-max 参数。\n", "Error: '\(cmd)' does not accept --normal-max.\n"), stderr)
                return nil
            }
            guard i + 1 < args.count, let v = Int(args[i + 1]) else {
                fputs(t(lang, "错误: --normal-max 需要一个整数参数（50~100）。\n", "Error: --normal-max requires an integer (50-100).\n"), stderr)
                return nil
            }
            guard AppConfig.isValidNormalMaxPercent(v) else {
                fputs(t(lang, "错误: --normal-max 必须在 50~100 之间（收到 \(v)）。\n", "Error: --normal-max must be between 50 and 100 (got \(v)).\n"), stderr)
                return nil
            }
            opts.normalMaxPercent = v
            i += 1
        case "--clamshell-keep-awake":
            guard allowClamshell else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 --clamshell-keep-awake 参数。\n", "Error: '\(cmd)' does not accept --clamshell-keep-awake.\n"), stderr)
                return nil
            }
            if requireClamshellValue {
                guard i + 1 < args.count, let parsed = parseBoolArg(args[i + 1]) else {
                    fputs(t(lang, "错误: config --clamshell-keep-awake 必须显式指定 on 或 off。\n", "Error: config --clamshell-keep-awake requires an explicit 'on' or 'off'.\n"), stderr)
                    return nil
                }
                opts.clamshellOpt = parsed
                i += 1
            } else {
                if i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                    guard let parsed = parseBoolArg(args[i + 1]) else {
                        fputs(t(lang, "错误: --clamshell-keep-awake 参数值无效 '\(args[i + 1])'（应为 on/off）。\n", "Error: invalid value '\(args[i + 1])' for --clamshell-keep-awake (expected on/off).\n"), stderr)
                        return nil
                    }
                    opts.clamshellOpt = parsed
                    i += 1
                } else {
                    opts.clamshellOpt = true
                }
            }
        default:
            fputs(t(lang, "错误: 子命令 \(cmd) 不支持参数 \(a)\n", "Error: unknown option '\(a)' for '\(cmd)'.\n"), stderr)
            return nil
        }
        i += 1
    }

    if let minP = opts.minPercent, let maxP = opts.maxPercent {
        guard AppConfig.isValidRange(min: minP, max: maxP) else {
            fputs(t(
                lang,
                "错误: 电量区间无效（\(minP)% ~ \(maxP)%）：需满足 10<=min<=80、30<=max<=100 且 max - min >= 20。\n",
                "Error: invalid battery range (\(minP)% ~ \(maxP)%): requires 10<=min<=80, 30<=max<=100, and max - min >= 20.\n"
            ), stderr)
            return nil
        }
    }

    return opts
}

private struct UpgradeJSONPayload: Encodable {
    let status: String
    let currentVersion: String
    let remoteVersion: String?
    let updateAvailable: Bool
    let sha256: String?
    let archiveName: String?
    let archiveURL: String?
    let htmlURL: String?
    let message: String
}

private func printUpgradeJSON(_ payload: UpgradeJSONPayload) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(payload), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

private func runUpgradeCommand(opts: ParsedOptions, lang: IPCLanguage, errPrefix: String) -> Int32 {
    do {
        let checkResult = try ReleaseUpdater.checkForUpdate()
        switch checkResult {
        case .noPublishedRelease(let current):
            let msg = t(
                lang,
                "暂未发布公开 GitHub Release 版本（当前 \(current)）。",
                "No public GitHub Release published yet (current: \(current))."
            )
            if opts.jsonOutput {
                printUpgradeJSON(UpgradeJSONPayload(
                    status: "no_published_release",
                    currentVersion: current,
                    remoteVersion: nil,
                    updateAvailable: false,
                    sha256: nil,
                    archiveName: nil,
                    archiveURL: nil,
                    htmlURL: nil,
                    message: msg
                ))
            } else {
                print(msg)
            }
            return 0

        case .upToDate(let current, let remote):
            let msg = t(
                lang,
                "MacDischarge 已是最新版本（\(current)）。",
                "MacDischarge is up to date (\(current))."
            )
            if opts.jsonOutput {
                printUpgradeJSON(UpgradeJSONPayload(
                    status: "up_to_date",
                    currentVersion: current,
                    remoteVersion: remote,
                    updateAvailable: false,
                    sha256: nil,
                    archiveName: nil,
                    archiveURL: nil,
                    htmlURL: nil,
                    message: msg
                ))
            } else {
                print(msg)
            }
            return 0

        case .updateAvailable(let info):
            let currentTag = "v\(BuildVersion.version)"
            let shortSha = String(info.expectedSHA256.prefix(12))
            if opts.checkOnly {
                let msg = t(
                    lang,
                    "发现新版本: \(info.tagName)（当前 \(currentTag)）· sha256:\(shortSha)",
                    "Update available: \(info.tagName) (current: \(currentTag)) · sha256:\(shortSha)"
                )
                if opts.jsonOutput {
                    printUpgradeJSON(UpgradeJSONPayload(
                        status: "update_available",
                        currentVersion: currentTag,
                        remoteVersion: info.tagName,
                        updateAvailable: true,
                        sha256: info.expectedSHA256,
                        archiveName: info.archiveName,
                        archiveURL: info.archiveURL.absoluteString,
                        htmlURL: info.htmlURL.absoluteString,
                        message: msg
                    ))
                } else {
                    print(msg)
                    print(t(lang, "运行 'mac-discharge upgrade' 可校验签名并安装。", "Run 'mac-discharge upgrade' to verify and install."))
                }
                return 0
            }

            if !opts.assumeYes {
                guard isatty(STDIN_FILENO) != 0 else {
                    fputs("\(errPrefix): \(t(lang, "非交互终端下请附加 --yes 参数确认升级。", "Non-interactive terminal requires --yes to proceed with upgrade."))\n", stderr)
                    return 2
                }
                let prompt = t(
                    lang,
                    "确认将 MacDischarge 从 \(currentTag) 升级到 \(info.tagName)（sha256:\(shortSha)）？[y/N]: ",
                    "Upgrade MacDischarge \(currentTag) -> \(info.tagName) (sha256:\(shortSha))? [y/N]: "
                )
                print(prompt, terminator: "")
                fflush(stdout)
                let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                guard answer == "y" || answer == "yes" else {
                    print(t(lang, "已取消升级。", "Upgrade canceled."))
                    return 0
                }
            }

            if !opts.jsonOutput {
                print(t(lang, "正在下载并校验 \(info.archiveName)…", "Downloading and verifying \(info.archiveName)…"))
            }
            let staged = try ReleaseUpdater.stageVerifiedRelease(info)
            if !opts.jsonOutput {
                print(t(
                    lang,
                    "SHA-256 与归档安全校验通过（\(shortSha)），正在通过 sudo 安装…",
                    "Verified SHA-256 & archive safety (\(shortSha)). Running privileged installer via sudo…"
                ))
            }
            try ReleaseUpdater.runPrivilegedCLIUpgrade(staged: staged, noLaunch: false)
            let doneMsg = t(
                lang,
                "已将 MacDischarge 升级至 \(info.tagName)。",
                "Upgraded MacDischarge to \(info.tagName)."
            )
            if opts.jsonOutput {
                printUpgradeJSON(UpgradeJSONPayload(
                    status: "upgraded",
                    currentVersion: currentTag,
                    remoteVersion: info.tagName,
                    updateAvailable: false,
                    sha256: info.expectedSHA256,
                    archiveName: info.archiveName,
                    archiveURL: info.archiveURL.absoluteString,
                    htmlURL: info.htmlURL.absoluteString,
                    message: doneMsg
                ))
            } else {
                print(doneMsg)
            }
            return 0
        }
    } catch let err as ReleaseUpdaterError {
        fputs("\(errPrefix): \(err.localizedMessage(lang: lang))\n", stderr)
        return 1
    } catch {
        fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
        return 1
    }
}

private func runCLI() -> Int32 {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    guard let extracted = extractLangFlag(from: rawArgs) else {
        return 2
    }
    let lang = extracted.lang
    let args = extracted.args

    guard let cmd = args.first else {
        printUsage(lang: lang)
        return 0
    }

    if cmd == "-h" || cmd == "--help" || cmd == "help" {
        printUsage(lang: lang)
        return 0
    }

    let errPrefix = t(lang, "错误", "Error")
    let client = IPCClient()

    switch cmd {
    case "version":
        guard parseOptions(
            for: cmd, args: args,
            allowJSON: false, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            lang: lang
        ) != nil else {
            return 2
        }
        print("CLI:       v\(BuildVersion.version) (api=v\(BuildVersion.apiVersion))")
        if let hs = try? client.hello(timeoutSec: 2) {
            print("Daemon:    running api=v\(hs.apiVersion) build=\(hs.daemonBuildId) hash=\(hs.daemonSourceHash.isEmpty ? "legacy" : String(hs.daemonSourceHash.prefix(12)))")
        } else {
            print("Daemon:    \(t(lang, "未运行", "not running"))")
        }
        return 0

    case "status":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        do {
            let resp = try client.send(IPCRequest(command: "status"))
            guard resp.ok, let st = resp.status else {
                let msg = formatResponseError(resp, defaultZh: "读取状态失败", defaultEn: "Failed to read status", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
            if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
            return 0
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "mode":
        guard args.count >= 2 else {
            fputs("\(errPrefix): \(t(lang, "子命令 mode 需要指定模式：managed 或 normal。", "'mode' requires a target: managed or normal."))\n", stderr)
            return 2
        }
        guard let targetMode = ControlMode(rawValue: args[1].lowercased()) else {
            fputs("\(errPrefix): \(t(lang, "无效模式 '\(args[1])'（仅支持 managed 或 normal）。", "invalid mode '\(args[1])' (expected managed or normal)."))\n", stderr)
            return 2
        }
        let allowManagedOpts = (targetMode == .managed)
        let allowNormalOpts = (targetMode == .normal)
        guard let opts = parseOptions(
            for: "mode \(targetMode.rawValue)",
            args: args,
            startIndex: 2,
            allowJSON: true,
            allowRange: allowManagedOpts,
            allowNormalMax: allowNormalOpts,
            allowClamshell: allowManagedOpts,
            requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        let req = IPCRequest(
            command: "set_mode",
            controlMode: targetMode,
            minBatteryPercent: opts.minPercent,
            maxBatteryPercent: opts.maxPercent,
            normalMaxBatteryPercent: opts.normalMaxPercent,
            clamshellKeepAwake: opts.clamshellOpt
        )
        do {
            let resp = try client.send(req)
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "切换模式失败", defaultEn: "Failed to switch mode", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "discharge":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        do {
            let resp = try client.send(IPCRequest(command: "force_discharge"))
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "立即放电失败", defaultEn: "Failed to start discharge", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "recharge":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        do {
            let resp = try client.send(IPCRequest(command: "force_recharge"))
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "立即充电失败", defaultEn: "Failed to start charging", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "on":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: true, allowClamshell: true, requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        let req = IPCRequest(
            command: "set_enabled",
            enabled: true,
            minBatteryPercent: opts.minPercent,
            maxBatteryPercent: opts.maxPercent,
            clamshellKeepAwake: opts.clamshellOpt
        )
        do {
            let resp = try client.send(req)
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "操作失败", defaultEn: "Operation failed", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "off":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        do {
            let resp = try client.send(IPCRequest(command: "set_enabled", enabled: false))
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "操作失败", defaultEn: "Operation failed", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "full-charge":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        do {
            let resp = try client.send(IPCRequest(
                command: "set_mode",
                controlMode: .normal,
                normalCeilingEnabled: false
            ))
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "操作失败", defaultEn: "Operation failed", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "toggle":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            lang: lang
        ) else {
            return 2
        }
        do {
            let resp = try client.send(IPCRequest(command: "toggle"))
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "切换失败", defaultEn: "Toggle failed", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "config":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: true, allowNormalMax: true, allowClamshell: true, requireClamshellValue: true,
            lang: lang
        ) else {
            return 2
        }
        guard opts.minPercent != nil || opts.maxPercent != nil || opts.normalMaxPercent != nil || opts.clamshellOpt != nil else {
            fputs("\(errPrefix): \(t(lang, "请至少提供 --min、--max、--normal-max 或 --clamshell-keep-awake 参数。", "Provide at least one of --min, --max, --normal-max, or --clamshell-keep-awake."))\n", stderr)
            return 2
        }
        do {
            let resp = try client.send(IPCRequest(
                command: "set_config",
                minBatteryPercent: opts.minPercent,
                maxBatteryPercent: opts.maxPercent,
                normalMaxBatteryPercent: opts.normalMaxPercent,
                clamshellKeepAwake: opts.clamshellOpt
            ))
            if resp.ok, let st = resp.status {
                if opts.jsonOutput { printStatusJSON(st) } else { printStatusHuman(st, lang: lang) }
                return 0
            } else {
                let msg = formatResponseError(resp, defaultZh: "更新配置失败", defaultEn: "Failed to update config", lang: lang)
                fputs("\(errPrefix): \(msg)\n", stderr)
                return 1
            }
        } catch {
            fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
            return 1
        }

    case "upgrade":
        guard let opts = parseOptions(
            for: cmd, args: args,
            allowJSON: true, allowRange: false, allowClamshell: false, requireClamshellValue: false,
            allowUpgradeFlags: true, lang: lang
        ) else {
            return 2
        }
        return runUpgradeCommand(opts: opts, lang: lang, errPrefix: errPrefix)

    default:
        fputs("\(errPrefix): \(t(lang, "未知子命令 '\(cmd)'", "unknown command '\(cmd)'"))\n\n", stderr)
        printUsage(lang: lang)
        return 2
    }
}

exit(runCLI())
