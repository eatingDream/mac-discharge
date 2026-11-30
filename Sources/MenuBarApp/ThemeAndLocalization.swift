import AppKit
import Foundation
import IPCProtocol
import SwiftUI

enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum ResolvedLanguage: String {
    case zh
    case en
}

enum AppLanguage: String, CaseIterable {
    case system
    case zh
    case en

    var resolved: ResolvedLanguage {
        switch self {
        case .zh:
            return .zh
        case .en:
            return .en
        case .system:
            if let first = Locale.preferredLanguages.first?.lowercased(), first.hasPrefix("zh") {
                return .zh
            }
            return .en
        }
    }
}

enum L10n {
    @inline(__always)
    static func t(_ lang: ResolvedLanguage, _ zh: String, _ en: String) -> String {
        lang == .zh ? zh : en
    }

    static func adapterProtocol(_ raw: String, lang: ResolvedLanguage) -> String {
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
}

struct ThemePalette {
    let isDark: Bool

    // Surfaces
    let bg: Color
    let card: Color
    let card2: Color
    let tooltipBg: Color
    let pill: Color
    let pillHover: Color
    let segmentTrack: Color
    let segmentActiveBg: Color
    let hitGhost: Color

    // Borders & dividers
    let line: Color
    let line2: Color
    let outerBorder: Color
    let subtleBorder: Color
    let subtleHoverBorder: Color
    let tooltipBorder: Color
    let tooltipShadow: Color

    // Interactive tints & chart
    let hoverTint: Color
    let pressedTint: Color
    let rowHoverTint: Color
    let rowPressedTint: Color
    let chartHoverBg: Color
    let chartGridLine: Color

    // Text hierarchy
    let fg: Color
    let fg2: Color
    let muted: Color
    let faint: Color

    // Semantic accents
    let accent: Color
    let accentSoft: Color
    let green: Color
    let greenSoft: Color
    let red: Color
    let redSoft: Color
    let amber: Color
    let amberSoft: Color

    // Battery range bar
    let batteryTrough: Color
    let batteryShellStroke: Color
    let batteryNub: Color
    let batteryFillLowPower: Color
    let batteryFillRed: Color
    let batteryFillNormal: Color
    let batteryFillGreen: Color
    let batteryCapsuleFill: Color
    let batteryCapsuleStroke: Color
    let batteryCapsuleShadowActive: Color
    let batteryCapsuleShadowIdle: Color
    let batteryNotchNeutral: Color

    // Toggle switch
    let toggleTrackOff: Color
    let toggleKnob: Color

    static let dark = ThemePalette(
        isDark: true,
        bg: Color(red: 0.102, green: 0.102, blue: 0.118),                  // #1a1a1e
        card: Color(red: 0.137, green: 0.137, blue: 0.153),                // #232327
        card2: Color(red: 0.122, green: 0.122, blue: 0.137),               // #1f1f23
        tooltipBg: Color(red: 0.165, green: 0.165, blue: 0.188),           // #2a2a30
        pill: Color(red: 0.176, green: 0.176, blue: 0.200),                // #2d2d33
        pillHover: Color(red: 0.216, green: 0.216, blue: 0.243),           // #37373e
        segmentTrack: Color(red: 0.102, green: 0.102, blue: 0.118),        // #1a1a1e
        segmentActiveBg: Color(red: 0.220, green: 0.224, blue: 0.255),     // #383941
        hitGhost: Color.white.opacity(0.001),
        line: Color(red: 0.200, green: 0.200, blue: 0.224),                // #333339
        line2: Color(red: 0.173, green: 0.173, blue: 0.196),               // #2c2c32
        outerBorder: Color.white.opacity(0.09),
        subtleBorder: Color.white.opacity(0.08),
        subtleHoverBorder: Color.white.opacity(0.18),
        tooltipBorder: Color.white.opacity(0.14),
        tooltipShadow: Color.black.opacity(0.45),
        hoverTint: Color.white.opacity(0.055),
        pressedTint: Color.white.opacity(0.085),
        rowHoverTint: Color.white.opacity(0.045),
        rowPressedTint: Color.white.opacity(0.075),
        chartHoverBg: Color.white.opacity(0.05),
        chartGridLine: Color.white.opacity(0.08),
        fg: Color(red: 0.929, green: 0.929, blue: 0.945),                  // #ededf1
        fg2: Color(red: 0.725, green: 0.725, blue: 0.757),                 // #b9b9c1
        muted: Color(red: 0.612, green: 0.612, blue: 0.651),               // #9c9ca6
        faint: Color(red: 0.518, green: 0.518, blue: 0.561),               // #84848f
        accent: Color(red: 0.647, green: 0.706, blue: 0.988),              // #a5b4fc
        accentSoft: Color(red: 0.169, green: 0.173, blue: 0.278),          // #2b2c47
        green: Color(red: 0.204, green: 0.827, blue: 0.600),               // #34d399
        greenSoft: Color(red: 0.082, green: 0.216, blue: 0.165),           // #15372a
        red: Color(red: 0.973, green: 0.443, blue: 0.443),                 // #f87171
        redSoft: Color(red: 0.275, green: 0.129, blue: 0.141),             // #462124
        amber: Color(red: 0.949, green: 0.710, blue: 0.267),               // #f2b544
        amberSoft: Color(red: 0.247, green: 0.196, blue: 0.125),           // #3f3220
        batteryTrough: Color(red: 0.086, green: 0.086, blue: 0.102),       // #16161a
        batteryShellStroke: Color.white.opacity(0.16),
        batteryNub: Color.white.opacity(0.22),
        batteryFillLowPower: Color(red: 0.96, green: 0.78, blue: 0.24),    // #f5c73d
        batteryFillRed: Color(red: 0.973, green: 0.443, blue: 0.443),      // #f87171
        batteryFillNormal: Color(red: 0.93, green: 0.93, blue: 0.95),      // #ededf2
        batteryFillGreen: Color(red: 0.204, green: 0.827, blue: 0.600),    // #34d399
        batteryCapsuleFill: Color(red: 0.96, green: 0.96, blue: 0.98),
        batteryCapsuleStroke: Color.clear,
        batteryCapsuleShadowActive: Color.black.opacity(0.72),
        batteryCapsuleShadowIdle: Color.black.opacity(0.56),
        batteryNotchNeutral: Color.black.opacity(0.26),
        toggleTrackOff: Color(red: 0.216, green: 0.216, blue: 0.243),
        toggleKnob: Color.white
    )

    static let light = ThemePalette(
        isDark: false,
        bg: Color(red: 0.953, green: 0.953, blue: 0.965),                  // #f3f3f6
        card: Color.white,                                                 // #ffffff
        card2: Color(red: 0.925, green: 0.925, blue: 0.945),               // #ececf1
        tooltipBg: Color.white,
        pill: Color(red: 0.910, green: 0.914, blue: 0.937),                // #e8e9ef
        pillHover: Color(red: 0.863, green: 0.867, blue: 0.898),           // #dcdde5
        segmentTrack: Color(red: 0.918, green: 0.922, blue: 0.945),        // #eaebf1
        segmentActiveBg: Color.white,
        hitGhost: Color.black.opacity(0.001),
        line: Color.black.opacity(0.095),
        line2: Color.black.opacity(0.065),
        outerBorder: Color.black.opacity(0.12),
        subtleBorder: Color.black.opacity(0.09),
        subtleHoverBorder: Color.black.opacity(0.18),
        tooltipBorder: Color.black.opacity(0.12),
        tooltipShadow: Color.black.opacity(0.16),
        hoverTint: Color.black.opacity(0.045),
        pressedTint: Color.black.opacity(0.08),
        rowHoverTint: Color.black.opacity(0.035),
        rowPressedTint: Color.black.opacity(0.065),
        chartHoverBg: Color.black.opacity(0.05),
        chartGridLine: Color.black.opacity(0.08),
        fg: Color(red: 0.086, green: 0.086, blue: 0.106),                  // #16161b
        fg2: Color(red: 0.275, green: 0.282, blue: 0.329),                 // #464854
        muted: Color(red: 0.420, green: 0.427, blue: 0.478),               // #6b6d7a
        faint: Color(red: 0.537, green: 0.545, blue: 0.596),               // #898b98
        accent: Color(red: 0.310, green: 0.365, blue: 0.847),              // #4f5dd8
        accentSoft: Color(red: 0.914, green: 0.925, blue: 0.996),          // #e9ecfe
        green: Color(red: 0.016, green: 0.471, blue: 0.341),               // #047857 (>=4.5:1 on greenSoft)
        greenSoft: Color(red: 0.882, green: 0.976, blue: 0.941),           // #e1f9f0
        red: Color(red: 0.725, green: 0.110, blue: 0.110),                 // #b91c1c (>=4.5:1 on redSoft)
        redSoft: Color(red: 0.996, green: 0.910, blue: 0.910),             // #fee8e8
        amber: Color(red: 0.725, green: 0.451, blue: 0.000),               // #b97300
        amberSoft: Color(red: 0.996, green: 0.953, blue: 0.863),           // #fef3dc
        batteryTrough: Color(red: 0.902, green: 0.906, blue: 0.929),       // #e6e7ed
        batteryShellStroke: Color.black.opacity(0.16),
        batteryNub: Color.black.opacity(0.24),
        batteryFillLowPower: Color(red: 0.88, green: 0.65, blue: 0.04),    // #e0a60a
        batteryFillRed: Color(red: 0.863, green: 0.149, blue: 0.149),      // #dc2626
        batteryFillNormal: Color(red: 0.18, green: 0.19, blue: 0.23),      // #2e303b (native macOS Light battery dark ink)
        batteryFillGreen: Color(red: 0.020, green: 0.588, blue: 0.412),    // #059669
        batteryCapsuleFill: Color.white,
        batteryCapsuleStroke: Color.black.opacity(0.22),
        batteryCapsuleShadowActive: Color.black.opacity(0.30),
        batteryCapsuleShadowIdle: Color.black.opacity(0.20),
        batteryNotchNeutral: Color.black.opacity(0.26),
        toggleTrackOff: Color(red: 0.816, green: 0.820, blue: 0.855),      // #d0d1da
        toggleKnob: Color.white
    )
}

enum HighImpactAction: String, CaseIterable, Equatable {
    case dischargeNow = "discharge_now"
    case off = "off"
}

final class AppPreferences: ObservableObject {
    private static let appearanceKey = "com.macdischarge.appearance"
    private static let languageKey = "com.macdischarge.language"
    private static let autoUpdateKey = "com.macdischarge.autoUpdateEnabled"
    private static let dismissedConfirmsKey = "md.dismissedConfirms"

    @Published var appearance: AppAppearance {
        didSet {
            guard appearance != oldValue else { return }
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
            onAppearanceChanged?(appearance)
        }
    }

    @Published var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            UserDefaults.standard.set(language.rawValue, forKey: Self.languageKey)
            onLanguageChanged?(language)
        }
    }

    @Published var autoUpdateEnabled: Bool {
        didSet {
            guard autoUpdateEnabled != oldValue else { return }
            UserDefaults.standard.set(autoUpdateEnabled, forKey: Self.autoUpdateKey)
            onAutoUpdateChanged?(autoUpdateEnabled)
        }
    }

    @Published var systemIsDark: Bool
    @Published private(set) var dismissedConfirms: Set<String>

    var onAppearanceChanged: ((AppAppearance) -> Void)?
    var onLanguageChanged: ((AppLanguage) -> Void)?
    var onAutoUpdateChanged: ((Bool) -> Void)?

    private var appearanceKVO: NSKeyValueObservation?
    private var themeNotificationObserver: NSObjectProtocol?

    var isDark: Bool {
        switch appearance {
        case .dark: return true
        case .light: return false
        case .system: return systemIsDark
        }
    }

    var palette: ThemePalette {
        isDark ? .dark : .light
    }

    var lang: ResolvedLanguage {
        language.resolved
    }

    var ipcLang: IPCLanguage {
        lang == .zh ? .zh : .en
    }

    func t(_ zh: String, _ en: String) -> String {
        L10n.t(lang, zh, en)
    }

    func isConfirmDismissed(_ action: HighImpactAction) -> Bool {
        dismissedConfirms.contains(action.rawValue)
    }

    func dismissConfirm(_ action: HighImpactAction) {
        guard dismissedConfirms.insert(action.rawValue).inserted else { return }
        UserDefaults.standard.set(Array(dismissedConfirms).sorted(), forKey: Self.dismissedConfirmsKey)
    }

    init() {
        let savedApp = UserDefaults.standard.string(forKey: Self.appearanceKey)
            .flatMap(AppAppearance.init(rawValue:)) ?? .system
        let savedLang = UserDefaults.standard.string(forKey: Self.languageKey)
            .flatMap(AppLanguage.init(rawValue:)) ?? .system
        let savedAutoUpdate = (UserDefaults.standard.object(forKey: Self.autoUpdateKey) as? Bool) ?? true
        let savedDismissed = UserDefaults.standard.stringArray(forKey: Self.dismissedConfirmsKey) ?? []
        self.appearance = savedApp
        self.language = savedLang
        self.autoUpdateEnabled = savedAutoUpdate
        self.systemIsDark = Self.detectSystemIsDark()
        self.dismissedConfirms = Set(savedDismissed)

        appearanceKVO = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshSystemAppearance()
            }
        }

        themeNotificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshSystemAppearance()
        }
    }

    deinit {
        cleanup()
    }

    func cleanup() {
        appearanceKVO?.invalidate()
        appearanceKVO = nil
        if let obs = themeNotificationObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            themeNotificationObserver = nil
        }
    }

    func refreshSystemAppearance() {
        let next = Self.detectSystemIsDark()
        if systemIsDark != next {
            systemIsDark = next
        }
    }

    static func detectSystemIsDark() -> Bool {
        if let best = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) {
            return best == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}
