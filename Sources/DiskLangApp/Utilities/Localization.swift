import SwiftUI

public enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case en

    public var id: String { rawValue }

    public func label(isEnglish: Bool) -> String {
        switch self {
        case .system: return isEnglish ? "System" : "跟随系统"
        case .zhHans: return "中文"
        case .en: return "English"
        }
    }
}

public enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    public func label(isEnglish: Bool) -> String {
        switch self {
        case .system: return isEnglish ? "Follow System" : "跟随系统"
        case .light: return isEnglish ? "Light" : "浅色模式"
        case .dark: return isEnglish ? "Dark" : "深色模式"
        }
    }
}

/// Global reactive settings for bilingual UI (Chinese / English) and macOS Light/Dark appearance.
@MainActor
@Observable
public final class AppSettings {
    public static let shared = AppSettings()

    public var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "DiskLang.language") }
    }

    public var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "DiskLang.appearance") }
    }

    public init() {
        let savedLang = UserDefaults.standard.string(forKey: "DiskLang.language") ?? AppLanguage.system.rawValue
        self.language = AppLanguage(rawValue: savedLang) ?? .system
        let savedApp = UserDefaults.standard.string(forKey: "DiskLang.appearance") ?? AppAppearance.system.rawValue
        self.appearance = AppAppearance(rawValue: savedApp) ?? .system
    }

    public var isEnglish: Bool {
        switch language {
        case .en: return true
        case .zhHans: return false
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "zh"
            return !preferred.lowercased().hasPrefix("zh")
        }
    }

    /// Concise bilingual string helper: `L("中文", "English")`.
    public func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    public func toggleLanguage() {
        language = isEnglish ? .zhHans : .en
    }
}
