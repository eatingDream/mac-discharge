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
        return "MagSafe 电源"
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
        mac-discharge — 面向 Apple Silicon MacBook 的区间循环放电与充电上限工具（非特权客户端）

        用法:
          mac-discharge status [--json] [--lang auto|zh|en]
              查看适配器输入、电池充放、电池温度、整机负载与当前控电模式

          mac-discharge mode <managed|normal> [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake [on|off]] [--json]
              切换「区间循环」(managed) 或「充电上限」(normal) 模式（已在区间循环中重复执行不会跳阶段）

          mac-discharge discharge [--json]
              在区间循环中立即放电（阻断外电充入，要求当前电量 > 下限）

          mac-discharge recharge [--json]
              在区间循环中立即回充至上限（要求当前电量 < 上限）

          mac-discharge on [--min <10-80>] [--max <30-100>] [--clamshell-keep-awake [on|off]] [--json]
              开启「区间循环」并立即放电（区间要求 max - min >= 20）

          mac-discharge off [--json]
              停用控电（关闭阻断、停充与充电上限），恢复系统默认充电

          mac-discharge full-charge [--json]
              切换为「充满 100%」（保留已保存的充电上限，切回 mode normal 可恢复上限）

          mac-discharge toggle [--json]
              切换开启 / 停用「区间循环」

          mac-discharge config [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake <on|off>] [--json]
              修改区间 [min, max]（max - min >= 20）、充电上限（50~100%，100=充满 100%）或合盖保持唤醒开关

          mac-discharge upgrade [--check] [--yes] [--no-launch] [--json]
              检查 GitHub Releases 最新版本，或通过已授权守护进程免密升级（旧版守护进程回退 sudo）

          mac-discharge version
              查看前台 CLI 与后台服务版本

        全局选项:
          --lang <auto|zh|en>    覆盖输出语言（也可通过 MACDISCHARGE_LANG 环境变量设置）
        """
    } else {
        text = """
        mac-discharge — Precision battery cycling & charge-limit CLI for Apple Silicon MacBooks (unprivileged client)

        Usage:
          mac-discharge status [--json] [--lang auto|zh|en]
              Show adapter input, battery flow, battery temp, system load, and control policy

          mac-discharge mode <managed|normal> [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake [on|off]] [--json]
              Switch between Range Cycle (managed) and Charge Limit (normal) idempotently

          mac-discharge discharge [--json]
              Discharge Now in Range Cycle mode (blocks AC input; requires battery > min)

          mac-discharge recharge [--json]
              Recharge Now to upper ceiling in Range Cycle mode (requires battery < max)

          mac-discharge on [--min <10-80>] [--max <30-100>] [--clamshell-keep-awake [on|off]] [--json]
              Enter Range Cycle and block AC input immediately (requires max - min >= 20)

          mac-discharge off [--json]
              Turn Off control and return to system default charging

          mac-discharge full-charge [--json]
              Switch to Full 100% temporarily (preserves saved charge limit)

          mac-discharge toggle [--json]
              Atomically toggle Range Cycle on / off

          mac-discharge config [--min <10-80>] [--max <30-100>] [--normal-max <50-100>] [--clamshell-keep-awake <on|off>] [--json]
              Update Range Cycle [min, max] (gap >= 20), Charge Limit (50-100; 100 = Full 100%), or Keep Awake Closed

          mac-discharge upgrade [--check] [--yes] [--no-launch] [--json]
              Check GitHub Releases or perform zero-prompt daemon upgrade (falls back to sudo if offline)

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
        modeText = t(lang, "恢复供电中 · 正在重试恢复外接供电（等待硬件回读确认）", "Restoring AC · retrying restoration (awaiting hardware read-back)")
    } else if st.batteryPercent < 0 {
        modeText = t(lang, "电量待确认 · 无法读取可靠电池电量", "Battery Unknown · unable to read reliable percentage")
    } else {
        switch st.displayControlMode {
        case .off:
            modeText = t(lang, "已停用 · 控电已停用 · 系统默认充电", "Off · Control off · System default charging")
        case .full:
            if pluggedIn {
                modeText = st.isEffectivelyCharging
                    ? t(lang, "充满 100% · 充电中", "Full 100% · Charging")
                    : t(lang, "充满 100% · 外电直通", "Full 100% · On AC")
            } else {
                modeText = t(lang, "充满 100% · 电池供电", "Full 100% · On Battery")
            }
        case .normalCeiling:
            if st.normalCeilingActive {
                if st.chargeInhibited {
                    modeText = t(lang, "充电上限 · \(st.normalMaxBatteryPercent)%（外电直通）", "Charge Limit · \(st.normalMaxBatteryPercent)% (AC hold)")
                } else if st.adapterBlocked {
                    modeText = t(lang, "充电上限 · \(st.normalMaxBatteryPercent)%（限充维持）", "Charge Limit · \(st.normalMaxBatteryPercent)% (cap hold)")
                } else {
                    modeText = t(lang, "充电上限 · \(st.normalMaxBatteryPercent)%", "Charge Limit · \(st.normalMaxBatteryPercent)%")
                }
            } else if pluggedIn {
                modeText = st.isEffectivelyCharging
                    ? t(lang, "充电上限 · 正在充至 \(st.normalMaxBatteryPercent)%", "Charge Limit · Charging to \(st.normalMaxBatteryPercent)%")
                    : t(lang, "充电上限 · 目标 \(st.normalMaxBatteryPercent)%", "Charge Limit · Target \(st.normalMaxBatteryPercent)%")
            } else {
                modeText = t(lang, "充电上限 · 电池供电（目标 \(st.normalMaxBatteryPercent)%）", "Charge Limit · On Battery (target \(st.normalMaxBatteryPercent)%)")
            }
        case .managed:
            switch st.cyclePhase {
            case .discharging:
                if st.cycleTransition == "hit_ceiling" {
                    modeText = t(
                        lang,
                        "区间循环中 · 达到 \(st.maxBatteryPercent)% 上限，正在放电至 \(st.minBatteryPercent)%",
                        "Cycling · Reached \(st.maxBatteryPercent)% ceiling, discharging to \(st.minBatteryPercent)%"
                    )
                } else if pluggedIn {
                    modeText = st.adapterBlocked
                        ? t(lang, "区间循环 · 正在放电至 \(st.minBatteryPercent)%", "Range Cycle · Discharging to \(st.minBatteryPercent)%")
                        : t(lang, "区间循环 · 阻断待确认", "Range Cycle · Verifying AC block")
                } else {
                    modeText = t(lang, "区间循环 · 未插电（放电至 \(st.minBatteryPercent)%）", "Range Cycle · On Battery (to \(st.minBatteryPercent)%)")
                }
            case .recharging:
                if st.cycleTransition == "hit_floor" || st.autoRestoredReason == "low_battery_floor" {
                    let floorPct = st.autoRestoredAtPercent ?? st.minBatteryPercent
                    if pluggedIn && st.isEffectivelyCharging {
                        modeText = t(
                            lang,
                            "区间循环中 · 触达 \(floorPct)% 下限，正在回充至 \(st.maxBatteryPercent)%",
                            "Cycling · Hit \(floorPct)% floor, recharging to \(st.maxBatteryPercent)%"
                        )
                    } else if pluggedIn {
                        modeText = t(
                            lang,
                            "区间循环中 · 触达 \(floorPct)% 下限，待回充至 \(st.maxBatteryPercent)%",
                            "Cycling · Hit \(floorPct)% floor, waiting to recharge to \(st.maxBatteryPercent)%"
                        )
                    } else {
                        modeText = t(
                            lang,
                            "区间循环中 · 触达 \(floorPct)% 下限（未插电，插电后将回充至 \(st.maxBatteryPercent)%）",
                            "Cycling · Hit \(floorPct)% floor (unplugged, will recharge to \(st.maxBatteryPercent)% on AC)"
                        )
                    }
                } else if pluggedIn {
                    modeText = st.isEffectivelyCharging
                        ? t(lang, "区间循环 · 正在回充至 \(st.maxBatteryPercent)%", "Range Cycle · Recharging to \(st.maxBatteryPercent)%")
                        : t(lang, "区间循环 · 已插电，待回充至 \(st.maxBatteryPercent)%", "Range Cycle · Plugged in (waiting to \(st.maxBatteryPercent)%)")
                } else {
                    modeText = t(lang, "区间循环 · 未插电，待回充至 \(st.maxBatteryPercent)%", "Range Cycle · Unplugged (waiting to \(st.maxBatteryPercent)%)")
                }
            case .holding:
                if st.maxBatteryPercent >= 100 {
                    if pluggedIn {
                        modeText = st.batteryPercent >= 100
                            ? t(lang, "区间循环 · 已充满 100%", "Range Cycle · Full 100%")
                            : t(lang, "区间循环 · 已插电（目标 100%）", "Range Cycle · Plugged in (target 100%)")
                    } else {
                        modeText = t(lang, "区间循环 · 电池供电（目标 100%）", "Range Cycle · On Battery (target 100%)")
                    }
                } else {
                    if pluggedIn {
                        modeText = st.chargeInhibited
                            ? t(lang, "区间循环 · 外电直通保持 \(st.maxBatteryPercent)%", "Range Cycle · Holding \(st.maxBatteryPercent)% on AC")
                            : t(lang, "区间循环 · 保持 \(st.maxBatteryPercent)%", "Range Cycle · Holding \(st.maxBatteryPercent)%")
                    } else {
                        modeText = t(lang, "区间循环 · 电池供电（上限 \(st.maxBatteryPercent)%）", "Range Cycle · On Battery (limit \(st.maxBatteryPercent)%)")
                    }
                }
            case .idle:
                modeText = t(lang, "控电已停用 · 系统默认充电", "Control off · System default charging")
            }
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

    let clamshellText = st.localizedClamshellDetail(lang: lang)
    let battStr = st.batteryPercent >= 0 ? "\(st.batteryPercent)%" : t(lang, "未知", "Unknown")
    let tempLine = st.batteryTempC.map { String(format: "%.1f°C", $0) }
    let modeLabel = ceilingModeDisplay(st.ceilingMode, lang: lang)
    let targetSuffix: String
    if st.controlMode == .managed {
        switch st.cyclePhase {
        case .recharging:
            targetSuffix = pluggedIn && st.isEffectivelyCharging
                ? t(lang, " · 回充至 \(st.maxBatteryPercent)%", " · recharging -> \(st.maxBatteryPercent)%")
                : t(lang, " · 待充至 \(st.maxBatteryPercent)%", " · waiting to \(st.maxBatteryPercent)%")
        case .holding:
            targetSuffix = st.maxBatteryPercent >= 100
                ? t(lang, " · 充满后外电直通", " · AC after full")
                : t(lang, " · 保持 \(st.maxBatteryPercent)%", " · holding \(st.maxBatteryPercent)%")
        case .discharging:
            targetSuffix = pluggedIn
                ? t(lang, " · 放电至 \(st.minBatteryPercent)%", " · discharging -> \(st.minBatteryPercent)%")
                : t(lang, " · 阻断待命", " · block standby")
        case .idle:
            targetSuffix = ""
        }
    } else {
        targetSuffix = ""
    }

    let normalCeilingText: String
    if st.controlOff {
        normalCeilingText = t(lang, "已停用（系统默认充电）", "Off (system default charging)")
    } else if st.normalMaxBatteryPercent >= 100 {
        normalCeilingText = t(lang, "充满 100%", "Full 100%")
    } else if st.normalCeilingEnabled {
        normalCeilingText = st.normalCeilingActive
            ? t(lang, "\(st.normalMaxBatteryPercent)%（已开启 · 限充维持）", "\(st.normalMaxBatteryPercent)% (enabled · active)")
            : t(lang, "\(st.normalMaxBatteryPercent)%（已开启）", "\(st.normalMaxBatteryPercent)% (enabled)")
    } else {
        normalCeilingText = t(lang, "\(st.normalMaxBatteryPercent)%（已暂停 · 当前充满 100%）", "\(st.normalMaxBatteryPercent)% (paused · Full 100%)")
    }

    print("\(t(lang, "状态", "State")): \(modeText)")
    print("\(t(lang, "适配器输入", "Adapter Input")): \(plugStateText)")
    print("\(t(lang, "电池充放", "Battery Flow")): \(battStr) | \(batteryFlow)")
    if let tempStr = tempLine {
        print("\(t(lang, "电池温度", "Battery Temp")): \(tempStr)")
    }
    if st.systemHealthPercent != nil || st.rawHealthPercent != nil || st.cycleCount != nil {
        var healthParts: [String] = []
        if let sys = st.systemHealthPercent {
            healthParts.append(t(lang, "系统 \(sys)%", "System \(sys)%"))
        }
        if let raw = st.rawHealthPercent {
            healthParts.append(String(format: t(lang, "真实 %.1f%%", "True %.1f%%"), raw))
        }
        if let cyc = st.cycleCount {
            healthParts.append(t(lang, "\(cyc) 次循环", "\(cyc) cycles"))
        }
        print("\(t(lang, "电池健康", "Battery Health")): \(healthParts.joined(separator: " · "))")
    }
    if st.systemLoadWatts > 0.1 {
        print("\(t(lang, "整机负载", "System Load")): \(formatWatts(st.systemLoadWatts))")
    }
    print(t(
        lang,
        "电量区间: [\(st.minBatteryPercent)% ~ \(st.maxBatteryPercent)%]（上限策略: \(modeLabel)\(targetSuffix)）",
        "Range: [\(st.minBatteryPercent)% ~ \(st.maxBatteryPercent)%] (ceiling: \(modeLabel)\(targetSuffix))"
    ))
    print("\(t(lang, "充电上限", "Charge Limit")): \(normalCeilingText)")
    print("\(t(lang, "合盖保持唤醒", "Keep Awake Closed")): \(clamshellText)")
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
        let pct = st.autoRestoredAtPercent.map { "\($0)%" } ?? t(lang, "下限", "floor")
        switch reason {
        case "low_battery_floor":
            if st.controlMode == .managed {
                if pluggedIn && st.isEffectivelyCharging {
                    print("\(t(lang, "循环阶段", "Cycle Phase")): \(t(lang, "区间循环中 · 触达 \(pct) 下限，正在回充至 \(st.maxBatteryPercent)%", "Cycling · Hit \(pct) floor, recharging to \(st.maxBatteryPercent)%"))")
                } else if pluggedIn {
                    print("\(t(lang, "循环阶段", "Cycle Phase")): \(t(lang, "区间循环中 · 触达 \(pct) 下限，待回充至 \(st.maxBatteryPercent)%", "Cycling · Hit \(pct) floor, waiting to recharge to \(st.maxBatteryPercent)%"))")
                } else {
                    print("\(t(lang, "循环阶段", "Cycle Phase")): \(t(lang, "区间循环中 · 触达 \(pct) 下限（未插电，插电后将回充至 \(st.maxBatteryPercent)%）", "Cycling · Hit \(pct) floor (unplugged, will recharge to \(st.maxBatteryPercent)% on AC)"))")
                }
            } else {
                print("\(t(lang, "循环阶段", "Cycle Phase")): \(t(lang, "触达 \(pct) 下限，已恢复充电", "Hit \(pct) floor, charging restored"))")
            }
        case "cold_boot_low_margin":
            print("\(t(lang, "循环阶段", "Cycle Phase")): \(t(lang, "区间循环中 · 重启后电量接近下限，正在回充至 \(st.maxBatteryPercent)%", "Cycling · Near floor after reboot, recharging to \(st.maxBatteryPercent)%"))")
        case "battery_unreadable":
            print("\(t(lang, "安全保护", "Safety Guard")): \(t(lang, "无法读取可靠电量，已安全恢复供电", "Battery reading unavailable; restored AC safely"))")
        case "thermal_safety":
            print("\(t(lang, "安全保护", "Safety Guard")): \(t(lang, "高温保护介入 · 已暂停放电并恢复供电（降至 41°C 以下可恢复）", "Thermal guard active · Discharging paused (cools to <= 41°C to resume)"))")
        case "sleep_guard_failed":
            print("\(t(lang, "安全保护", "Safety Guard")): \(t(lang, "合盖保持唤醒失效，已暂停放电并恢复供电", "Keep Awake Closed guard failed; discharging paused"))")
        case "external_sleep_restored":
            print("\(t(lang, "安全保护", "Safety Guard")): \(t(lang, "检测到外部恢复系统休眠设置，已暂停放电并恢复供电", "External tool restored system sleep; discharging paused"))")
        case "corrupt_runtime_state_safe_restore":
            print("\(t(lang, "安全保护", "Safety Guard")): \(t(lang, "运行状态文件损坏，已安全重置为默认供电", "Corrupt runtime state; safely reset to default charging"))")
        case "corrupt_handoff_safe_restore":
            print("\(t(lang, "安全保护", "Safety Guard")): \(t(lang, "交接状态文件损坏，已安全恢复供电", "Corrupt handoff state; restored charging safely"))")
        default:
            let safeReason = localizedErrorMessage(code: nil, fallback: reason, lang: lang)
            print("\(t(lang, "安全保护", "Safety Guard")): \(safeReason)")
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
    var noLaunch = false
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
        case "--no-launch":
            guard allowUpgradeFlags else {
                fputs(t(lang, "错误: 子命令 \(cmd) 不支持 --no-launch 参数。\n", "Error: '\(cmd)' does not accept --no-launch.\n"), stderr)
                return nil
            }
            opts.noLaunch = true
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

private func runUpgradeCommand(opts: ParsedOptions, client: IPCClient, lang: IPCLanguage, errPrefix: String) -> Int32 {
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
            if opts.checkOnly {
                let msg = t(
                    lang,
                    "发现新版本: \(info.tagName)（当前 \(currentTag)）",
                    "Update available: \(info.tagName) (current: \(currentTag))"
                )
                if opts.jsonOutput {
                    printUpgradeJSON(UpgradeJSONPayload(
                        status: "update_available",
                        currentVersion: currentTag,
                        remoteVersion: info.tagName,
                        updateAvailable: true,
                        archiveName: info.archiveName,
                        archiveURL: info.archiveURL.absoluteString,
                        htmlURL: info.htmlURL.absoluteString,
                        message: msg
                    ))
                } else {
                    print(msg)
                    print(t(lang, "运行 'mac-discharge upgrade --yes' 可直接免密升级。", "Run 'mac-discharge upgrade --yes' to install."))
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
                    "确认将 MacDischarge 从 \(currentTag) 升级到 \(info.tagName)？[y/N]: ",
                    "Upgrade MacDischarge \(currentTag) -> \(info.tagName)? [y/N]: "
                )
                print(prompt, terminator: "")
                fflush(stdout)
                let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                guard answer == "y" || answer == "yes" else {
                    print(t(lang, "已取消升级。", "Upgrade canceled."))
                    return 0
                }
            }

            // 1. Prefer zero-sudo in-daemon upgrade when daemon >= v2.4.0 is running.
            if !opts.jsonOutput {
                print(t(lang, "正在通过后台服务升级至 \(info.tagName)…", "Upgrading to \(info.tagName) via background daemon…"))
            }
            var useLegacySudoFallback = false
            do {
                let resp = try client.send(IPCRequest(command: "apply_upgrade", noLaunch: opts.noLaunch))
                if resp.ok {
                    let emit = { (status: String, cur: String, rem: String?, matched: ReleaseInfo?, msg: String) -> Int32 in
                        if opts.jsonOutput {
                            printUpgradeJSON(UpgradeJSONPayload(
                                status: status, currentVersion: cur, remoteVersion: rem, updateAvailable: false,
                                archiveName: matched?.archiveName, archiveURL: matched?.archiveURL.absoluteString,
                                htmlURL: matched?.htmlURL.absoluteString, message: msg
                            ))
                        } else {
                            print(msg)
                        }
                        return 0
                    }
                    if let targetVer = resp.upgradedVersion {
                        return emit(
                            "upgraded", resp.currentVersion ?? currentTag, targetVer,
                            targetVer == info.tagName ? info : nil,
                            t(lang, "已将 MacDischarge 免密升级至 \(targetVer)。", "Upgraded MacDischarge to \(targetVer).")
                        )
                    }
                    let daemonCurrent = resp.currentVersion ?? currentTag
                    if resp.message == "no_published_release" {
                        return emit(
                            "no_published_release", daemonCurrent, nil, nil,
                            t(lang, "暂未发布公开 GitHub Release 版本（当前 \(daemonCurrent)）。", "No public GitHub Release published yet (current: \(daemonCurrent)).")
                        )
                    }
                    return emit(
                        "up_to_date", daemonCurrent, resp.remoteVersion, nil,
                        t(lang, "MacDischarge 已是最新版本（\(daemonCurrent)）。", "MacDischarge is up to date (\(daemonCurrent)).")
                    )
                }
                if ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(response: resp) {
                    useLegacySudoFallback = true
                } else {
                    let msg = formatResponseError(resp, defaultZh: "升级失败", defaultEn: "Upgrade failed", lang: lang)
                    fputs("\(errPrefix): \(msg)\n", stderr)
                    return 1
                }
            } catch {
                if ReleaseUpdater.shouldFallbackToPrivilegedUpgrade(error: error) {
                    useLegacySudoFallback = true
                } else {
                    fputs("\(errPrefix): \(formatCaughtError(error, lang: lang))\n", stderr)
                    return 1
                }
            }

            // 2. Legacy fallback ONLY when daemon is pre-v2.4.0 (unknown_command) or unreachable.
            guard useLegacySudoFallback else { return 1 }
            guard isatty(STDIN_FILENO) != 0 else {
                fputs(
                    "\(errPrefix): \(t(lang, "当前守护进程版本低于 v2.4.0，不支持后台无终端自动升级；请先手动执行一次 'mac-discharge upgrade' 或在菜单栏点击升级完成首次授权。\n", "Running daemon predates v2.4.0 zero-prompt self-upgrade; run 'mac-discharge upgrade' in an interactive terminal or click Upgrade in the menu bar once.\n"))",
                    stderr
                )
                return 2
            }
            if !opts.jsonOutput {
                print(t(lang, "当前守护进程尚不支持免密自升级，正在下载并校验归档 \(info.archiveName)…", "Running daemon predates self-upgrade; downloading and validating \(info.archiveName)…"))
            }
            let staged = try ReleaseUpdater.stageVerifiedRelease(info)
            if !opts.jsonOutput {
                print(t(
                    lang,
                    "归档安全校验通过，正在通过 sudo 完成首次自升级引导…",
                    "Archive safety validated. Running privileged installer via sudo…"
                ))
            }
            try ReleaseUpdater.runPrivilegedCLIUpgrade(staged: staged, noLaunch: opts.noLaunch)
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
    if cmd == "-V" || cmd == "--version" {
        print("v\(BuildVersion.version)")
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
        return runUpgradeCommand(opts: opts, client: client, lang: lang, errPrefix: errPrefix)

    default:
        fputs("\(errPrefix): \(t(lang, "未知子命令 '\(cmd)'", "unknown command '\(cmd)'"))\n\n", stderr)
        printUsage(lang: lang)
        return 2
    }
}

exit(runCLI())
