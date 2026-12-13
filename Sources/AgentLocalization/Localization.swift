import Foundation

/// The UI language is independent of provider/account identifiers and the CLI's
/// machine-readable output. Changes take effect on the next app launch.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case english = "en"
    case hebrew = "he"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: L10n.tr("System")
        case .english: "English"
        case .hebrew: "עברית"
        }
    }
}

/// A single resource bundle shared by SwiftUI, AppKit and user-facing errors.
/// English source text is the key, so missing translations remain readable.
public enum L10n {
    public static let preferenceKey = "appLanguage"

    /// Optional default for a language-specific preview bundle. Normal builds
    /// follow macOS, and an explicit user selection always takes precedence.
    public static var defaultPreference: AppLanguage {
        (Bundle.main.object(forInfoDictionaryKey: "APDefaultLanguage") as? String)
            .flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    // Resolve once: menus, stored presentation models and alerts all use the
    // same language until restart, including while a new preference is saved.
    public static let language = resolveLanguage(
        preference: ProcessInfo.processInfo.environment["AGENT_PROFILES_LANGUAGE"]
            ?? UserDefaults.standard.string(forKey: preferenceKey) ?? defaultPreference.rawValue,
        preferredLanguages: Locale.preferredLanguages
    )

    public static var isRightToLeft: Bool { language == .hebrew }
    public static var locale: Locale { locale(for: language) }

    private static let resources: Bundle = {
        let name = "AgentProfiles_AgentLocalization.bundle"
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(name),
            // The embedded CLI lives in Contents/Helpers, not Contents/MacOS.
            Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources").appendingPathComponent(name),
        ]
        for candidate in candidates.compactMap({ $0 }) {
            if let bundle = Bundle(url: candidate) { return bundle }
        }
        // SwiftPM's accessor may fatalError outside the build tree, so evaluate
        // it only after looking for the resource in the packaged application.
        return Bundle.module
    }()

    private static let englishBundle = languageBundle("en")
    private static let hebrewBundle = languageBundle("he")

    public static func resolveLanguage(preference: String?, preferredLanguages: [String]) -> AppLanguage {
        if let preference, let choice = AppLanguage(rawValue: preference), choice != .system {
            return choice
        }
        for identifier in preferredLanguages {
            let code = identifier.replacingOccurrences(of: "_", with: "-")
                .split(separator: "-").first?.lowercased()
            if code == "he" || code == "iw" { return .hebrew }
            if code == "en" { return .english }
        }
        return .english
    }

    public static func tr(_ key: String, _ arguments: CVarArg...) -> String {
        string(key, language: language, arguments: arguments)
    }

    /// Explicit language makes catalog/fallback tests independent of the Mac's
    /// preferred languages and does not mutate the user's settings.
    public static func string(_ key: String, language: AppLanguage, arguments: [CVarArg] = []) -> String {
        let bundle = language == .hebrew ? hebrewBundle : englishBundle
        let fallback = englishBundle.localizedString(forKey: key, value: key, table: nil)
        let template = bundle.localizedString(forKey: key, value: fallback, table: nil)
        // A provider name, account name or server message may contain "%".
        // Never treat it as a format unless this call supplies arguments.
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: locale(for: language), arguments: arguments)
    }

    private static func locale(for language: AppLanguage) -> Locale {
        let code = language == .hebrew ? "he" : "en"
        let current = Locale.current
        if current.language.languageCode?.identifier == code { return current }
        let region = current.region?.identifier ?? (language == .hebrew ? "IL" : "US")
        return Locale(identifier: "\(code)_\(region)")
    }

    private static func languageBundle(_ code: String) -> Bundle {
        guard let url = resources.url(forResource: code, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return resources }
        return bundle
    }
}
