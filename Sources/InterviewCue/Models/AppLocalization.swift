import Foundation

/// User-selectable interface language for InterviewCue.
public enum UILanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en

    public var id: String { rawValue }

    /// Resolves `.system` against `Locale.preferredLanguages`.
    public var resolved: ResolvedUILanguage {
        switch self {
        case .zhHans:
            return .zhHans
        case .en:
            return .en
        case .system:
            let primary = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return primary.hasPrefix("zh") ? .zhHans : .en
        }
    }

    public func displayName(in lang: ResolvedUILanguage) -> String {
        switch self {
        case .system:
            return lang.isChinese ? "跟随系统" : "System"
        case .zhHans:
            return "中文"
        case .en:
            return "English"
        }
    }
}

public enum ResolvedUILanguage: String, Equatable, Sendable {
    case zhHans
    case en

    public var isChinese: Bool { self == .zhHans }
}

/// Thread-safe active UI language helper used across models, services, and AppKit menus.
public enum AppLocalization {
    private static let lock = NSLock()
    private static var _current: ResolvedUILanguage = UILanguage.system.resolved

    public static var current: ResolvedUILanguage {
        lock.lock()
        defer { lock.unlock() }
        return _current
    }

    public static func set(_ language: UILanguage) {
        lock.lock()
        _current = language.resolved
        lock.unlock()
    }

    public static func t(_ zh: String, _ en: String) -> String {
        current.isChinese ? zh : en
    }

    public static func t(_ zh: String, _ en: String, lang: ResolvedUILanguage) -> String {
        lang.isChinese ? zh : en
    }
}
