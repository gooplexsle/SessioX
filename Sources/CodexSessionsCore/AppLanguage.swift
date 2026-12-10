import Foundation

public enum AppLanguage: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return L10n.string("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        }
    }

    public var locale: Locale {
        switch self {
        case .system:
            return Bundle.main.preferredLocalizations.first.map(Locale.init(identifier:)) ?? .autoupdatingCurrent
        case .simplifiedChinese, .english:
            return Locale(identifier: rawValue)
        }
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = AppLanguage(rawValue: value) ?? .system
    }
}
