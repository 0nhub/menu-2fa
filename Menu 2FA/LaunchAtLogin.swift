//
//  LaunchAtLogin.swift
//  Menu 2FA
//

import AppKit
import ServiceManagement

enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func toggle() {
        do {
            if isEnabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Menu 2FA: Launch at Login failed: \(error.localizedDescription)")
        }
    }
}

enum ContextMenuRow: CaseIterable {
    case settings
    case requireAuthentication
    case launchAtLogin
    case keepOpen
    case support
    case moreApps
    case quit

    var title: String {
        switch self {
        case .settings: return String(localized: "Settings")
        case .requireAuthentication: return String(localized: "Require Authentication")
        case .launchAtLogin: return String(localized: "Launch at Login")
        case .keepOpen: return String(localized: "Keep Open")
        case .support: return String(localized: "Support")
        case .moreApps: return String(localized: "More Apps")
        case .quit: return String(localized: "Quit")
        }
    }

    static let supportURL = URL(string: "https://sgroi.ga/Support/menu-2fa/")!
    static let moreAppsURL = URL(string: "https://apps.apple.com/developer/gabriel-sgroi/id6799928916")!

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = keyEquivalent.isEmpty ? [] : [.command]
        item.target = ContextMenuActions.shared
        item.isEnabled = true
        switch self {
        case .requireAuthentication:
            item.state = AppLock.isEnabled ? .on : .off
        case .launchAtLogin:
            item.state = LaunchAtLogin.isEnabled ? .on : .off
        case .keepOpen:
            item.state = CodesPanelPreferences.keepOpen ? .on : .off
        default:
            break
        }
        return item
    }

    private var action: Selector {
        switch self {
        case .settings: return #selector(ContextMenuActions.openSettings(_:))
        case .requireAuthentication: return #selector(ContextMenuActions.toggleAuthentication(_:))
        case .launchAtLogin: return #selector(ContextMenuActions.toggleLaunchAtLogin(_:))
        case .keepOpen: return #selector(ContextMenuActions.toggleKeepOpen(_:))
        case .support: return #selector(ContextMenuActions.openSupport(_:))
        case .moreApps: return #selector(ContextMenuActions.openMoreApps(_:))
        case .quit: return #selector(ContextMenuActions.quit(_:))
        }
    }

    private var keyEquivalent: String {
        switch self {
        case .settings: return ","
        case .quit: return "q"
        default: return ""
        }
    }
}

final class ContextMenuActions: NSObject {
    static let shared = ContextMenuActions()

    @objc func openSettings(_ sender: Any?) {
        AppLock.openSettingsAfterKeyEvent()
    }

    @objc func toggleAuthentication(_ sender: Any?) {
        AppLock.toggle { }
    }

    @objc func toggleLaunchAtLogin(_ sender: Any?) {
        LaunchAtLogin.toggle()
    }

    @objc func toggleKeepOpen(_ sender: Any?) {
        CodesPanelPreferences.keepOpen.toggle()
    }

    @objc func openSupport(_ sender: Any?) {
        ContextMenuRow.open(ContextMenuRow.supportURL)
    }

    @objc func openMoreApps(_ sender: Any?) {
        ContextMenuRow.open(ContextMenuRow.moreAppsURL)
    }

    @objc func quit(_ sender: Any?) {
        NSApp.terminate(nil)
    }
}
