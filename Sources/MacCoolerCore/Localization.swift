import Foundation

/// Turkish text is the key. Translations live in Localization/<language>.lproj, which
/// scripts/build-app.sh copies into the app. Without them the Turkish text is shown.
public func L(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .main, locale: appLocale)
}

/// Numbers and dates follow the language the app is shown in.
public let appLocale = Locale(identifier: Bundle.main.localizations.contains("tr")
    ? Bundle.main.preferredLocalizations.first ?? "tr" : "tr")

/// "%80" in Turkish, "80%" in English.
public func percent(_ value: Int) -> String {
    (Double(value) / 100).formatted(.percent.precision(.fractionLength(0)).locale(appLocale))
}
