//
//  Menu_2FAApp.swift
//  Menu 2FA
//

import AppKit
import Intents
import ObjectiveC
import SwiftUI
import WidgetKit

@main
enum Menu2FAMain {
    static func main() {
        AppLanguage.applyAtLaunch()
        let app = NSApplication.shared
        NSApplication.installSettingsShortcutSink()
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

extension NSApplication {
    static let openSettingsShortcut = Notification.Name("Menu2FAOpenSettingsShortcut")

    private static var didInstallSettingsShortcutSink = false
    private static var originalSendEvent: (@convention(c) (AnyObject, Selector, NSEvent) -> Void)?

    /// Cmd+, never reaches the menu or the key window. That path is what plays the error sound.
    static func installSettingsShortcutSink() {
        guard !didInstallSettingsShortcutSink else { return }
        didInstallSettingsShortcutSink = true
        guard let original = class_getInstanceMethod(NSApplication.self, #selector(sendEvent(_:))),
              let replacement = class_getInstanceMethod(NSApplication.self, #selector(menu2fa_sendEvent(_:)))
        else { return }
        originalSendEvent = unsafeBitCast(
            method_getImplementation(original),
            to: (@convention(c) (AnyObject, Selector, NSEvent) -> Void).self
        )
        method_setImplementation(original, method_getImplementation(replacement))
    }

    @objc func menu2fa_sendEvent(_ event: NSEvent) {
        if Self.isSettingsShortcut(event) {
            if !event.isARepeat {
                NotificationCenter.default.post(name: Self.openSettingsShortcut, object: nil)
            }
            return
        }
        if CodesPanelController.consumeEditingShortcut(event) {
            return
        }
        Self.originalSendEvent?(self, #selector(sendEvent(_:)), event)
    }

    private static func isSettingsShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        guard flags == .command else { return false }
        return event.charactersIgnoringModifiers?.lowercased() == ","
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItemController = StatusItemController(store: .shared)
    private static let storeAppPath = "/Applications/2FA.app"

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        applyOfficialAppIcon()
        terminateStoreBuildIfNeeded()
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        if let event = NSAppleEventManager.shared().currentAppleEvent {
            handleGetURLEvent(event, withReplyEvent: NSAppleEventDescriptor())
        }
        Self.hideAllWindows()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyOfficialAppIcon()
        terminateStoreBuildIfNeeded()
        #if DEBUG
        if runTransferSmokeTestIfRequested() { return }
        #endif
        AppLock.mirrorToAppGroup()
        LaunchItemStore.shared.republishForWidgets()
        WidgetShareProbe.run(
            accountCount: LaunchItemStore.shared.items.count,
            names: LaunchItemStore.shared.items.map(\.name)
        )
        WidgetCenter.shared.reloadAllTimelines()
        ProStore.shared.start()
        if ProStore.shared.isPro, LaunchItemStore.shared.syncsWithiCloud, iCloudListSync.hasAccount {
            NSUbiquitousKeyValueStore.default.synchronize()
        }
        statusItemController.install()
        installSettingsCommand()
        AppShortcuts.shared.install()
        NSApp.mainMenu?.items.first?.title = ""
        WidgetCopyBridge.afterCopy = {
            AppDelegate.hideAllWindows()
        }
        WidgetCopyBridge.startListening {
            WidgetCopyBridge.deliverPendingCopy()
        }

        if WidgetCopyBridge.hasPendingRequest() || Self.currentEventIsWidgetCopy() {
            WidgetCopyBridge.deliverPendingCopy()
            Self.hideAllWindows()
            return
        }

        Self.hideAllWindows()
    }

    #if DEBUG
    /// `-exportSmokeTest` / `-transferSmokeTest`: write CSV, parse it back (incl. Apple-style OTPAuth), exit.
    @discardableResult
    private func runTransferSmokeTestIfRequested() -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-exportSmokeTest") || args.contains("-transferSmokeTest") else { return false }

        let sample = [
            LaunchItem(
                name: "Smoke",
                secret: "JBSWY3DPEHPK3PXP",
                url: "https://example.com",
                username: "user",
                password: "pass",
                notes: "smoke"
            )
        ]

        do {
            let url = try AccountTransferIO.exportToDownloads(items: sample, reveal: false)
            let exported = try String(contentsOf: url, encoding: .utf8)
            let roundTrip = AccountCSVTransfer.parseCSV(exported)
            guard roundTrip.count == 1,
                  roundTrip[0].name == "Smoke",
                  TOTP.isValidSecret(roundTrip[0].secret)
            else {
                throw CocoaError(.fileReadCorruptFile)
            }

            // Apple Passwords often exports `otpauth://totp?secret=…` (no path label).
            let appleCSV = """
            Title,URL,Username,Password,Notes,OTPAuth
            Microsoft,https://microsoft.com,mike,secretpass,note,otpauth://totp?secret=JBSWY3DPEHPK3PXP&algorithm=SHA1&digits=6&period=30
            PasswordOnly,https://example.org,bob,hunter2,,
            """
            let appleItems = AccountCSVTransfer.parseCSV(appleCSV)
            guard appleItems.count == 2,
                  appleItems[0].name == "Microsoft",
                  TOTP.isValidSecret(appleItems[0].secret),
                  appleItems[1].name == "PasswordOnly",
                  appleItems[1].secret.isEmpty,
                  appleItems[1].password == "hunter2"
            else {
                throw CocoaError(.coderValueNotFound)
            }

            // German Numbers/Excel re-save: semicolon + localized headers.
            let germanCSV = """
            Titel;URL;Benutzername;Passwort;Notizen;OTPAuth
            Apple;https://apple.com;gabe;geheim;;otpauth://totp?secret=JBSWY3DPEHPK3PXP&algorithm=SHA1&digits=6&period=30
            """
            let germanItems = AccountCSVTransfer.parseCSV(germanCSV)
            guard germanItems.count == 1,
                  germanItems[0].name == "Apple",
                  germanItems[0].password == "geheim",
                  TOTP.isValidSecret(germanItems[0].secret)
            else {
                throw CocoaError(.coderInvalidValue)
            }

            FileHandle.standardError.write(
                Data("SMOKE_OK export=\(url.path) roundTrip=\(roundTrip.count) apple=\(appleItems.count) german=\(germanItems.count)\n".utf8)
            )
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("SMOKE_FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
    #endif

    private func applyOfficialAppIcon() {
        if let url = Bundle.main.url(forResource: "Menu2FALogo", withExtension: "png"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
            return
        }
        if let icon = NSImage(named: "AppIcon") ?? NSImage(named: "ApplicationIcon") {
            NSApp.applicationIconImage = icon
        }
    }

    private func installSettingsCommand() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        if appMenu.items.contains(where: { $0.action == #selector(openSettings(_:)) }) {
            return
        }
        let item = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettings(_:)),
            keyEquivalent: ","
        )
        item.target = self
        appMenu.insertItem(item, at: min(2, appMenu.items.count))

        if appMenu.items.contains(where: { $0.keyEquivalent.lowercased() == "w" && $0.keyEquivalentModifierMask.contains(.command) }) {
            return
        }
        let close = NSMenuItem(
            title: String(localized: "Close"),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        appMenu.insertItem(close, at: min(3, appMenu.items.count))
    }

    @objc
    private func openSettings(_ sender: Any?) {
        AppLock.openSettingsAfterKeyEvent()
    }

    private func terminateStoreBuildIfNeeded() {
        guard Bundle.main.bundleURL.path != Self.storeAppPath else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "ga.sgroi.menu-2fa") {
            guard app.bundleURL?.path == Self.storeAppPath else { continue }
            app.forceTerminate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.hideAllWindows()
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        false
    }

    nonisolated func application(_ application: NSApplication, handlerFor intent: INIntent) -> Any? {
        SelectAccountIntentHandler()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            Self.handleWidgetCopy(url)
        }
    }

    @objc
    func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: raw)
        else { return }
        Self.handleWidgetCopy(url)
    }

    static func handleWidgetCopy(_ url: URL) {
        guard let accountID = CopyLink.accountID(from: url) else { return }
        hideAllWindows()
        copyAccount(accountID)
        DispatchQueue.main.async {
            hideAllWindows()
        }
    }

    static func copyPendingWidgetCode() {
        WidgetCopyBridge.deliverPendingCopy()
    }

    private static func copyAccount(_ accountID: String) {
        let uuid = UUID(uuidString: accountID)
        let storeItem: LaunchItem? = {
            if let uuid {
                return LaunchItemStore.shared.items.first(where: { $0.id == uuid })
            }
            return LaunchItemStore.shared.items.first(where: { $0.name == accountID })
        }()
        let sharedItem: SharedAccount? = {
            let accounts = SharedAccountStore.loadAccounts()
            if let uuid {
                return accounts.first(where: { $0.id == uuid })
            }
            return accounts.first(where: { $0.name == accountID })
        }()
        let secret = storeItem?.secret ?? sharedItem?.secret
        let resolvedID = storeItem?.id.uuidString ?? sharedItem?.id.uuidString ?? accountID
        guard let secret, let code = TOTP.code(for: secret) else { return }
        Clipboard.copy(code)
        SharedAccountStore.markWidgetCopied(accountID: resolvedID)
        WidgetCenter.shared.reloadAllTimelines()
        hideAllWindows()
    }

    static func hideAllWindows() {
        EditorWindowController.shared.orderOut()
        for window in NSApp.windows {
            window.orderOut(nil)
        }
    }

    private static func currentEventIsWidgetCopy() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let raw = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: raw)
        else { return false }
        return CopyLink.accountID(from: url) != nil
    }
}

final class AppShortcuts {
    static let shared = AppShortcuts()
    private var monitor: Any?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
            guard flags == .command else { return event }

            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w":
                return EditorWindowController.shared.closeIfOpen() ? nil : event
            case "q":
                NSApp.terminate(nil)
                return nil
            default:
                return event
            }
        }
    }
}
