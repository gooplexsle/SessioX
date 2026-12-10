import Foundation

public enum L10n {
    private final class LanguageState: @unchecked Sendable {
        let lock = NSLock()
        var language: AppLanguage = .system
    }

    private static let state = LanguageState()

    public static var language: AppLanguage {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.language
    }

    public static func setLanguage(_ language: AppLanguage) {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.language = language
    }

    public static func string(_ key: String, _ arguments: CVarArg...) -> String {
        localizedString(key, arguments: arguments, language: language, bundle: .main)
    }

    static func localizedString(
        _ key: String, arguments: [CVarArg] = [], language: AppLanguage, bundle: Bundle
    ) -> String {
        let localized: String
        if language == .system {
            localized = bundle.localizedString(forKey: key, value: key, table: nil)
        } else if let directory = bundle.path(forResource: language.rawValue, ofType: "lproj"),
            let localizedBundle = Bundle(path: directory)
        {
            localized = localizedBundle.localizedString(forKey: key, value: key, table: nil)
        } else {
            localized = key
        }
        guard !arguments.isEmpty else { return localized }
        let locale = language == .system ? Locale.current : language.locale
        return String(format: localized, locale: locale, arguments: arguments)
    }
}
