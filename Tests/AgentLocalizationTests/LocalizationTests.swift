import Foundation
import Testing
@testable import AgentLocalization

@Suite("Localization")
struct LocalizationTests {
    @Test func explicitLanguageOverridesSystem() {
        #expect(L10n.resolveLanguage(preference: "he", preferredLanguages: ["en-US"]) == .hebrew)
        #expect(L10n.resolveLanguage(preference: "en", preferredLanguages: ["he-IL"]) == .english)
    }

    @Test func systemLanguageMatchesSupportedLanguage() {
        #expect(L10n.resolveLanguage(preference: "system", preferredLanguages: ["fr-FR", "he-IL", "en"]) == .hebrew)
        #expect(L10n.resolveLanguage(preference: nil, preferredLanguages: ["iw_IL"]) == .hebrew)
        #expect(L10n.resolveLanguage(preference: "invalid", preferredLanguages: ["en-GB", "he"]) == .english)
        #expect(L10n.resolveLanguage(preference: nil, preferredLanguages: ["ja"]) == .english)
    }

    @Test func loadsBothResourceBundles() {
        #expect(L10n.string("Language", language: .hebrew) == "שפה")
        #expect(L10n.string("Language", language: .english) == "Language")
    }

    @Test func unknownValuesArePreservedIncludingPercentSigns() {
        let value = "example@example.com — 100% custom %@"
        #expect(L10n.string(value, language: .hebrew) == value)
    }

    @Test func formatsRuntimeValuesWithoutTranslatingThem() {
        // Foundation adds bidi isolation around substitutions in RTL locales
        // on newer macOS versions. It does not change the substituted content.
        func visible(_ text: String) -> String {
            text.replacingOccurrences(of: "\u{2068}", with: "")
                .replacingOccurrences(of: "\u{2069}", with: "")
        }
        #expect(visible(L10n.string("No Claude profile named “%@”.", language: .hebrew,
                           arguments: ["Work 100%"]))
                == "לא נמצא פרופיל Claude בשם „Work 100%”.")
        #expect(visible(L10n.string("%@ of %@ left", language: .hebrew,
                           arguments: ["50%", "Claude"])) == "נותרו 50% מתוך Claude")
    }
}
