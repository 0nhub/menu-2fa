//
//  AppLanguage.swift
//  Menu 2FA
//

import AppKit
import Foundation

/// Optional override for app UI language. Empty = follow macOS.
enum AppLanguage {
    static let preferenceKey = "appLanguage"
    private static let appleLanguagesKey = "AppleLanguages"

    /// Codes shipped in `Localizable.xcstrings`.
    static let supportedCodes: [String] = [
        "ar", "de", "el", "en", "es", "fr", "he", "hi", "id", "it", "ja", "ko",
        "nl", "pl", "pt", "pt-BR", "pt-PT", "ru", "th", "tr", "uk", "zh-Hans"
    ]

    /// Empty string means automatic (macOS language).
    static var code: String {
        get { UserDefaults.standard.string(forKey: preferenceKey) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: preferenceKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: preferenceKey)
            }
            applyAppleLanguages()
        }
    }

    static var isAutomatic: Bool { code.isEmpty }

    static var menuCodes: [String] {
        supportedCodes.sorted {
            displayName(for: $0).localizedCaseInsensitiveCompare(displayName(for: $1)) == .orderedAscending
        }
    }

    static func displayName(for code: String) -> String {
        if code.isEmpty {
            return String(localized: "Automatic")
        }
        let native = Locale(identifier: code)
        return native.localizedString(forIdentifier: code)
            ?? Locale.current.localizedString(forIdentifier: code)
            ?? code
    }

    /// Call before UI loads so Bundle / String Catalog pick the override.
    static func applyAtLaunch() {
        applyAppleLanguages()
    }

    private static func applyAppleLanguages() {
        let preferred = UserDefaults.standard.string(forKey: preferenceKey) ?? ""
        if preferred.isEmpty {
            UserDefaults.standard.removeObject(forKey: appleLanguagesKey)
        } else {
            UserDefaults.standard.set([preferred], forKey: appleLanguagesKey)
        }
        UserDefaults.standard.synchronize()
    }

    /// Restarts the app so menus and catalogs reload in the chosen language.
    static func relaunch() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
}
