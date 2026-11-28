//
//  AppLock.swift
//  Menu 2FA
//

import Foundation
import LocalAuthentication

enum AuthenticationGraceUnit: String, CaseIterable, Identifiable {
    case immediately
    case minutes
    case hours
    case days
    case weeks

    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .immediately: return 0
        case .minutes: return 60
        case .hours: return 3_600
        case .days: return 86_400
        case .weeks: return 604_800
        }
    }

    var label: String {
        switch self {
        case .immediately: return String(localized: "Immediately")
        case .minutes: return String(localized: "Minutes")
        case .hours: return String(localized: "Hours")
        case .days: return String(localized: "Days")
        case .weeks: return String(localized: "Weeks")
        }
    }
}

struct AuthenticationGrace: Equatable {
    var count: Int
    var unit: AuthenticationGraceUnit

    var interval: TimeInterval {
        guard unit != .immediately else { return 0 }
        return TimeInterval(min(999, max(1, count))) * unit.seconds
    }

    static var current: AuthenticationGrace {
        AuthenticationGrace(interval: AppLock.graceInterval)
    }

    init(count: Int, unit: AuthenticationGraceUnit) {
        self.count = min(999, max(1, count))
        self.unit = unit
    }

    init(interval: TimeInterval) {
        let seconds = Int(interval.rounded())
        guard seconds > 0 else {
            self.count = 10
            self.unit = .immediately
            return
        }
        let units: [(AuthenticationGraceUnit, Int)] = [
            (.weeks, 604_800),
            (.days, 86_400),
            (.hours, 3_600),
            (.minutes, 60)
        ]
        for (unit, size) in units where seconds.isMultiple(of: size) {
            let count = seconds / size
            if (1...999).contains(count) {
                self.count = count
                self.unit = unit
                return
            }
        }
        self.count = min(999, max(1, Int((Double(seconds) / 60).rounded())))
        self.unit = .minutes
    }
}

enum AppLock {
    private static let storageKey = "requireAuthentication"

    static var isEnabled: Bool {
        get { AppGroup.bool(forKey: storageKey) }
        set { AppGroup.set(newValue, forKey: storageKey) }
    }

    /// Seconds to skip another prompt after a successful sign-in. Zero asks every time.
    static var graceInterval: TimeInterval {
        get { max(0, AppGroup.double(forKey: AppGroup.authenticationGraceKey)) }
        set { AppGroup.set(max(0, newValue), forKey: AppGroup.authenticationGraceKey) }
    }

    private static var sessionUnlocked = false
    private static var suppressSessionEnd = 0
    static var settingsOpenPending = false

    static var needsPrompt: Bool {
        guard isEnabled else { return false }
        if graceInterval > 0 { return !isWithinGrace }
        return !sessionUnlocked
    }

    /// Opens Settings on the next turn so Cmd+, is finished before the window becomes key.
    static func openSettingsAfterKeyEvent() {
        settingsOpenPending = true
        DispatchQueue.main.async {
            EditorWindowController.shared.show()
            settingsOpenPending = false
        }
    }

    /// Keeps the current sign-in while Settings opens from the codes panel.
    static func beginSettingsTransition() {
        suppressSessionEnd += 1
    }

    static func endSettingsTransition() {
        suppressSessionEnd = max(0, suppressSessionEnd - 1)
    }

    /// With “Immediately”, the next codes open asks again. An open visit still covers Settings.
    static func endImmediateSession() {
        guard suppressSessionEnd == 0, graceInterval == 0 else { return }
        sessionUnlocked = false
    }

    static func mirrorToAppGroup() {
        AppGroup.set(isEnabled, forKey: storageKey)
    }

    /// Touch ID when available, otherwise the Mac login password.
    static func authenticate(
        reason: String = String(localized: "Authenticate to access Menu 2FA"),
        completion: @escaping (Bool) -> Void
    ) {
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Cancel")

        var error: NSError?
        let policy = LAPolicy.deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: &error) else {
            NSLog("Menu 2FA: LocalAuthentication unavailable: \(error?.localizedDescription ?? "unknown")")
            completion(false)
            return
        }

        context.evaluatePolicy(policy, localizedReason: reason) { success, evaluateError in
            if let evaluateError {
                NSLog("Menu 2FA: LocalAuthentication failed: \(evaluateError.localizedDescription)")
            }
            completion(success)
        }
    }

    /// Gates a privileged action. If locking is off, or the last sign-in is still inside the chosen duration, runs immediately.
    static func authorizeIfNeeded(
        reason: String = String(localized: "Authenticate to access Menu 2FA"),
        completion: @escaping (Bool) -> Void
    ) {
        guard needsPrompt else {
            completion(true)
            return
        }
        authenticate(reason: reason) { success in
            if success {
                noteSuccess()
            }
            completion(success)
        }
    }

    private static var isWithinGrace: Bool {
        let interval = graceInterval
        guard interval > 0 else { return false }
        let granted = AppGroup.double(forKey: AppGroup.authenticationGrantedAtKey)
        guard granted > 0 else { return false }
        return Date().timeIntervalSince1970 < granted + interval
    }

    private static func noteSuccess() {
        sessionUnlocked = true
        AppGroup.set(Date().timeIntervalSince1970, forKey: AppGroup.authenticationGrantedAtKey)
    }

    /// Toggle preference. Enabling/disabling both require a successful system auth.
    static func toggle(completion: @escaping () -> Void) {
        let enabling = !isEnabled
        let reason = enabling
            ? String(localized: "Authenticate to enable app lock")
            : String(localized: "Authenticate to disable app lock")

        authenticate(reason: reason) { success in
            DispatchQueue.main.async {
                if success {
                    isEnabled = enabling
                    noteSuccess()
                }
                completion()
            }
        }
    }
}
