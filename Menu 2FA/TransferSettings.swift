//
//  TransferSettings.swift
//  Menu 2FA
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TransferPane: View {
    @Environment(LaunchItemStore.self) private var store

    var body: some View {
        SettingsContent {
            SettingsGroup(
                title: String(localized: "Import"),
                description: String(localized: "Import accounts from a CSV file. Rows can include titles, URLs, usernames, passwords, notes, and one-time codes.")
            ) {
                Button(String(localized: "Import")) {
                    TransferFilePanels.importCSV { url in
                        importAccounts(from: url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }

            SettingsGroup(
                title: String(localized: "Export"),
                description: String(localized: "Click a folder once, then click Export. The CSV is saved in that folder and is not encrypted.")
            ) {
                Button(String(localized: "Export")) {
                    TransferFilePanels.exportCSV { url in
                        exportAccounts(to: url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(store.items.isEmpty)
            }

            SettingsGroup(
                title: String(localized: "Delete All Data"),
                description: String(localized: "Permanently removes every account from this Mac. If iCloud Sync is on, other Macs are cleared too. This can’t be undone.")
            ) {
                Button(String(localized: "Delete All Data"), role: .destructive) {
                    deleteAllData()
                }
                .controlSize(.large)
                .disabled(store.items.isEmpty)
            }
        }
    }

    private func deleteAllData() {
        TransferFilePanels.confirmDeleteAll {
            AppLock.authenticate(
                reason: String(localized: "Authenticate to delete all Menu 2FA data")
            ) { success in
                DispatchQueue.main.async {
                    guard success else { return }
                    store.removeAllAccounts()
                }
            }
        }
    }

    private func exportAccounts(to url: URL) {
        do {
            let saved = try AccountTransferIO.exportCSV(items: store.items, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([saved])
        } catch {
            TransferFilePanels.alert(
                title: String(localized: "Export Failed"),
                message: error.localizedDescription
            )
        }
    }

    private func importAccounts(from url: URL) {
        do {
            let result = try AccountTransferIO.importFromFile(at: url, into: store)
            TransferFilePanels.alert(
                title: String(localized: "Import Complete"),
                message: String(
                    format: String(localized: "%lld added, %lld updated."),
                    result.added,
                    result.updated
                )
            )
        } catch {
            TransferFilePanels.alert(
                title: String(localized: "Import Failed"),
                message: String(localized: "This CSV could not be read. Use a Passwords export with Title, URL, Username, Password, Notes, OTPAuth.")
            )
        }
    }
}

/// File panels for the accessory app: briefly become a regular app or the dialog never appears.
enum TransferFilePanels {
    static func importCSV(onPick: @escaping (URL) -> Void) {
        DispatchQueue.main.async {
            withRegularActivation {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = false
                panel.allowedContentTypes = [.commaSeparatedText, .plainText, .text]
                panel.allowsOtherFileTypes = true
                panel.title = String(localized: "Import")
                panel.prompt = String(localized: "Import")
                panel.message = String(localized: "Import accounts from a CSV file. Rows can include titles, URLs, usernames, passwords, notes, and one-time codes.")
                panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                NSApp.activate(ignoringOtherApps: true)
                guard panel.runModal() == .OK, let url = panel.url else { return }
                onPick(url)
            }
        }
    }

    static func exportCSV(onPick: @escaping (URL) -> Void) {
        DispatchQueue.main.async {
            withRegularActivation {
                let panel = NSOpenPanel()
                // macOS 27 derives these from allowedContentTypes. Set the types first, then the flags.
                panel.allowedContentTypes = []
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = false
                panel.canCreateDirectories = true
                panel.prompt = String(localized: "Export")
                panel.title = String(localized: "Export")
                panel.message = String(localized: "Click a folder once, then click Export. The CSV is saved in that folder and is not encrypted.")
                panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                NSApp.activate(ignoringOtherApps: true)
                guard panel.runModal() == .OK, let directory = panel.url else { return }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return }
                let started = directory.startAccessingSecurityScopedResource()
                defer {
                    if started {
                        directory.stopAccessingSecurityScopedResource()
                    }
                }
                onPick(directory.appendingPathComponent(AccountTransferIO.exportCSVFilename()))
            }
        }
    }

    static func alert(title: String, message: String) {
        DispatchQueue.main.async {
            withRegularActivation {
                let alert = NSAlert()
                alert.alertStyle = .informational
                alert.messageText = title
                alert.informativeText = message
                alert.addButton(withTitle: String(localized: "OK"))
                let host = EditorWindowController.shared.windowForSessionCheck()
                let level = host?.level ?? .normal
                alert.window.level = NSWindow.Level(rawValue: max(level.rawValue + 1, NSWindow.Level.floating.rawValue))
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
                host?.makeKeyAndOrderFront(nil)
            }
        }
    }

    static func confirmDeleteAll(onConfirm: @escaping () -> Void) {
        DispatchQueue.main.async {
            withRegularActivation {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = String(localized: "Erase all accounts?")
                alert.informativeText = String(localized: "Permanently removes every account from this Mac. If iCloud Sync is on, other Macs are cleared too. This can’t be undone.")
                alert.addButton(withTitle: String(localized: "Delete All Data"))
                let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
                cancel.keyEquivalent = "\u{1b}"
                alert.buttons.first?.hasDestructiveAction = true
                let host = EditorWindowController.shared.windowForSessionCheck()
                let level = host?.level ?? .normal
                alert.window.level = NSWindow.Level(rawValue: max(level.rawValue + 1, NSWindow.Level.floating.rawValue))
                NSApp.activate(ignoringOtherApps: true)
                let result = alert.runModal()
                host?.makeKeyAndOrderFront(nil)
                if result == .alertFirstButtonReturn {
                    onConfirm()
                }
            }
        }
    }

    private static func withRegularActivation(_ work: @escaping () -> Void) {
        let previous = NSApp.activationPolicy()
        if previous != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        // Let AppKit finish promoting to a regular app before the modal runs.
        DispatchQueue.main.async {
            work()
            if previous != .regular {
                NSApp.setActivationPolicy(previous)
            }
            EditorWindowController.shared.windowForSessionCheck()?.makeKeyAndOrderFront(nil)
        }
    }
}
