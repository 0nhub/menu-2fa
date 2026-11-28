//
//  GeneralSettings.swift
//  Menu 2FA
//

import AppKit
import SwiftUI

struct GeneralPane: View {
    @Environment(LaunchItemStore.self) private var store
    @Environment(ProStore.self) private var pro
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var requireAuthentication = AppLock.isEnabled
    @State private var graceCount = AuthenticationGrace.current.count
    @State private var graceUnit = AuthenticationGrace.current.unit
    @State private var iCloudSync = iCloudListSync.isEnabled
    @State private var appLanguage = AppLanguage.code
    @FocusState private var focusedField: SettingsNumberField?

    private enum SettingsNumberField: Hashable {
        case grace
    }

    var body: some View {
        SettingsContent {
            SettingsGroup(title: String(localized: "Startup")) {
                SettingsRow(
                    title: String(localized: "Launch at Login"),
                    description: String(localized: "Open 2FA when you log in.")
                ) {
                    Toggle("", isOn: launchAtLoginBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            SettingsGroup(title: String(localized: "Language")) {
                SettingsRow(
                    title: String(localized: "App Language"),
                    description: String(localized: "By default, 2FA follows your Mac language. Choose another language to override it. The app restarts when you change this.")
                ) {
                    Picker("", selection: languageBinding) {
                        Text(AppLanguage.displayName(for: "")).tag("")
                        ForEach(AppLanguage.menuCodes, id: \.self) { code in
                            Text(AppLanguage.displayName(for: code)).tag(code)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(minWidth: 160, alignment: .trailing)
                }
            }

            SettingsGroup(title: String(localized: "iCloud")) {
                SettingsRow(
                    title: String(localized: "Sync Accounts"),
                    description: String(localized: "Optional. Keeps your accounts on your other Macs.")
                ) {
                    Toggle("", isOn: iCloudSyncBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            SettingsGroup(title: String(localized: "Security")) {
                SettingsRow(
                    title: String(localized: "Require Authentication"),
                    description: String(localized: "Ask for Touch ID or your Mac password before opening codes or Settings.")
                ) {
                    Toggle("", isOn: requireAuthenticationBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Ask again")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        if graceUnit != .immediately {
                            numberField(graceCountBinding, focus: .grace)
                        }
                        Picker("Ask again", selection: graceUnitBinding) {
                            ForEach(AuthenticationGraceUnit.allCases) { unit in
                                Text(unit.label).tag(unit)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(minWidth: 140, alignment: .leading)
                        Spacer(minLength: 0)
                    }
                    Text("After you sign in, codes and Settings open again without asking until this time has passed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
            requireAuthentication = AppLock.isEnabled
            let grace = AuthenticationGrace.current
            graceCount = grace.count
            graceUnit = grace.unit
            iCloudSync = store.syncsWithiCloud
            appLanguage = AppLanguage.code
        }
    }

    private var languageBinding: Binding<String> {
        Binding(
            get: { appLanguage },
            set: { newValue in
                guard newValue != appLanguage else { return }
                appLanguage = newValue
                AppLanguage.code = newValue
                confirmLanguageRelaunch()
            }
        )
    }

    private func confirmLanguageRelaunch() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Restart to change language?")
        alert.informativeText = String(localized: "2FA needs to restart for the new language to take effect.")
        alert.addButton(withTitle: String(localized: "Restart"))
        let later = alert.addButton(withTitle: String(localized: "Later"))
        later.keyEquivalent = "\u{1b}"
        if alert.runModal() == .alertFirstButtonReturn {
            AppLanguage.relaunch()
        }
    }

    private func numberField(_ count: Binding<Int>, focus: SettingsNumberField) -> some View {
        HStack(spacing: 8) {
            TextField("", value: count, format: IntegerFormatStyle<Int>.number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
                .focused($focusedField, equals: focus)
                .onSubmit { finishEditing() }
            Stepper("", value: count, in: 1...999)
                .labelsHidden()
        }
    }

    private func finishEditing() {
        focusedField = nil
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private var graceCountBinding: Binding<Int> {
        Binding(
            get: { graceCount },
            set: { newValue in
                graceCount = min(999, max(1, newValue))
                storeGrace()
            }
        )
    }

    private var graceUnitBinding: Binding<AuthenticationGraceUnit> {
        Binding(
            get: { graceUnit },
            set: { newValue in
                if graceUnit == .immediately, newValue == .minutes {
                    graceCount = 10
                } else if graceUnit == .immediately, newValue != .immediately {
                    graceCount = 1
                }
                graceUnit = newValue
                finishEditing()
                storeGrace()
            }
        )
    }

    private func storeGrace() {
        AppLock.graceInterval = AuthenticationGrace(count: graceCount, unit: graceUnit).interval
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { _ in
                LaunchAtLogin.toggle()
                launchAtLogin = LaunchAtLogin.isEnabled
            }
        )
    }

    private var requireAuthenticationBinding: Binding<Bool> {
        Binding(
            get: { requireAuthentication },
            set: { target in
                guard target != requireAuthentication else { return }
                AppLock.toggle {
                    requireAuthentication = AppLock.isEnabled
                }
            }
        )
    }

    private var iCloudSyncBinding: Binding<Bool> {
        Binding(
            get: { pro.isPro && iCloudSync },
            set: { value in
                guard pro.isPro else {
                    EditorWindowController.shared.show(pane: .upgrade)
                    return
                }
                iCloudSync = value
                store.setSyncsWithiCloud(value)
            }
        )
    }
}
