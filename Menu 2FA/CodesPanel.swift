//
//  CodesPanel.swift
//  Menu 2FA
//

import AppKit
import SwiftUI

enum CodesPanelPreferences {
    private static let keepOpenKey = "keepCodesPanelOpen"

    static var keepOpen: Bool {
        get { UserDefaults.standard.bool(forKey: keepOpenKey) }
        set { UserDefaults.standard.set(newValue, forKey: keepOpenKey) }
    }
}

final class EditorLeaveGate {
    var confirm: () -> Bool = { true }
}

final class SearchFieldRegistry {
    fileprivate weak var field: SelectableSearchField?
}

@MainActor
@Observable
final class CodesPanelState {
    var query = ""
    /// Applied to filtering a beat after typing so huge lists stay responsive.
    private(set) var activeQuery = ""
    var isSearching = false
    var selection: UUID?
    /// Bumped only by keyboard move so the list can scroll without fighting mouse scrolling.
    var selectionScrollNonce = 0
    var openedID: UUID?
    var isEditing = false
    var isAdding = false

    var showsEditor: Bool { isEditing || isAdding }
    let leaveGate = EditorLeaveGate()
    var copiedID: UUID?
    var usernameCopiedID: UUID?
    var passwordCopiedID: UUID?
    var store: LaunchItemStore?
    private var copyFeedbackTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?

    func markCopied(_ id: UUID) {
        copiedID = id
        usernameCopiedID = nil
        passwordCopiedID = nil
        scheduleCopyClear { [self] in
            guard self.copiedID == id else { return }
            self.copiedID = nil
        }
    }

    func markUsernameCopied(_ id: UUID) {
        usernameCopiedID = id
        copiedID = nil
        passwordCopiedID = nil
        scheduleCopyClear { [self] in
            guard self.usernameCopiedID == id else { return }
            self.usernameCopiedID = nil
        }
    }

    func markPasswordCopied(_ id: UUID) {
        passwordCopiedID = id
        copiedID = nil
        usernameCopiedID = nil
        scheduleCopyClear { [self] in
            guard self.passwordCopiedID == id else { return }
            self.passwordCopiedID = nil
        }
    }

    private func scheduleCopyClear(_ clear: @escaping @MainActor () -> Void) {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            clear()
        }
    }

    var filtered: [LaunchItem] {
        let items = store?.items ?? []
        let needle = activeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items }
        return items.filter { $0.matchesSearch(needle) }
    }

    func scheduleFilterUpdate() {
        let snapshot = query
        filterTask?.cancel()
        let trimmed = snapshot.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            activeQuery = ""
            reconcileToVisibleRows()
            return
        }
        filterTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            activeQuery = snapshot
            reconcileToVisibleRows()
        }
    }

    func clearFilter() {
        filterTask?.cancel()
        query = ""
        activeQuery = ""
        reconcileToVisibleRows()
    }

    func reconcileToVisibleRows() {
        let ids = filtered.map(\.id)
        let needle = activeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if let selection, ids.contains(selection) { return }
        selection = needle.isEmpty ? nil : ids.first
    }

    func move(by delta: Int) {
        let ids = filtered.map(\.id)
        guard !ids.isEmpty else {
            selection = nil
            return
        }
        guard let selection, let index = ids.firstIndex(of: selection) else {
            self.selection = delta < 0 ? ids.last : ids.first
            selectionScrollNonce &+= 1
            return
        }
        let next = min(max(index + delta, 0), ids.count - 1)
        self.selection = ids[next]
        selectionScrollNonce &+= 1
    }

    func itemToCommit() -> LaunchItem? {
        let rows = filtered
        if let selection, let match = rows.first(where: { $0.id == selection }) {
            return match
        }
        return rows.first
    }
}

final class MenuInteractionLock {
    var isShowing = false
}

/// Visible list rows, so a right-click can open that account's menu.
final class RowMenuRegistry {
    private let rows = NSHashTable<RowMenuTarget>.weakObjects()

    func add(_ row: RowMenuTarget) { rows.add(row) }
    func remove(_ row: RowMenuTarget) { rows.remove(row) }

    func row(for event: NSEvent) -> RowMenuTarget? {
        let screenPoint = NSEvent.mouseLocation
        return rows.allObjects
            .filter { $0.contains(event) || $0.containsScreenPoint(screenPoint) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}

final class MenuInvocation: NSObject {
    weak var target: NSObject?
    let action: Selector
    let closesPanel: Bool

    init(target: NSObject?, action: Selector, closesPanel: Bool) {
        self.target = target
        self.action = action
        self.closesPanel = closesPanel
    }
}

@MainActor
final class CodesPanelController: NSObject, NSWindowDelegate {
    var onCopy: (LaunchItem) -> Void = { _ in }
    var onCopyUsername: (LaunchItem) -> Void = { _ in }
    var onCopyPassword: (LaunchItem) -> Void = { _ in }
    var makeMenu: () -> NSMenu = { NSMenu() }
    var statusButtonScreenRect: () -> NSRect? = { nil }
    var onShown: () -> Void = {}
    var onHidden: () -> Void = {}

    private let state = CodesPanelState()
    private let menuLock = MenuInteractionLock()
    private let rowMenus = RowMenuRegistry()
    private let searchFields = SearchFieldRegistry()
    private let hosting = NSHostingController(rootView: AnyView(EmptyView()))
    private var panel: CodesKeyPanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var pinnedTop: CGFloat = 0
    private var isSyncingHeight = false
    private var screenForClamp: NSScreen?

    var isVisible: Bool { panel?.isVisible == true }

    private static weak var shortcutTarget: CodesPanelController?

    /// Handles Cmd+A / copy / paste / cut before AppKit plays the unhandled-shortcut sound.
    static func consumeEditingShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let selector: Selector
        switch (flags, characters) {
        case (.command, "a"):
            selector = #selector(NSText.selectAll(_:))
        case (.command, "c"):
            selector = #selector(NSText.copy(_:))
        case (.command, "x"):
            selector = #selector(NSText.cut(_:))
        case (.command, "v"):
            selector = #selector(NSText.paste(_:))
        case (.command, "z"):
            selector = Selector(("undo:"))
        case ([.command, .shift], "z"):
            selector = Selector(("redo:"))
        default:
            return false
        }

        if selector == Selector(("undo:")) || selector == Selector(("redo:")) {
            _ = NSApp.sendAction(selector, to: nil, from: nil)
            return true
        }

        if let text = focusedText() {
            let clearsClipboard = selector == #selector(NSText.copy(_:)) || selector == #selector(NSText.cut(_:))
            if clearsClipboard, text.selectedRange.length == 0 { return true }
            if text.responds(to: selector) {
                _ = text.perform(selector, with: nil)
            } else {
                _ = NSApp.sendAction(selector, to: text, from: nil)
            }
            return true
        }

        if selector == #selector(NSText.selectAll(_:)), let target = shortcutTarget, target.isVisible {
            let key = NSApp.keyWindow
            if key == nil || key === target.panel {
                target.selectAllInSearch()
                return true
            }
        }

        if NSApp.sendAction(selector, to: nil, from: nil) {
            return true
        }
        return NSApp.keyWindow != nil || shortcutTarget?.isVisible == true
    }

    private static func focusedText() -> NSText? {
        var windows: [NSWindow] = []
        if let key = NSApp.keyWindow {
            windows.append(key)
        }
        if let panel = shortcutTarget?.panel, panel !== NSApp.keyWindow {
            windows.append(panel)
        }
        for window in windows {
            if let text = window.firstResponder as? NSText {
                return text
            }
            if let field = window.firstResponder as? NSTextField, let editor = field.currentEditor() {
                return editor
            }
        }
        return nil
    }

    func show(relativeTo button: NSView, store: LaunchItemStore) {
        state.store = store
        state.clearFilter()
        state.isSearching = false
        state.selection = nil

        Self.shortcutTarget = self
        let panel = ensurePanel()
        panel.ordersOutUntilShown = false
        EditorWindowController.shared.lowerBehindCodesPanel()
        if panel.contentViewController !== hosting {
            let root = CodesPanelView(
                state: state,
                menuLock: menuLock,
                rowMenus: rowMenus,
                searchFields: searchFields,
                makeMenu: { [weak self] in self?.makeMenu() ?? NSMenu() },
                onCopy: { [weak self] item in
                    self?.state.markCopied(item.id)
                    self?.onCopy(item)
                },
                onCopyUsername: { [weak self] item in
                    self?.state.markUsernameCopied(item.id)
                    self?.onCopyUsername(item)
                },
                onCopyPassword: { [weak self] item in
                    self?.state.markPasswordCopied(item.id)
                    self?.onCopyPassword(item)
                },
                onMenuChoice: { [weak self] invocation in self?.handleMenuChoice(invocation) },
                onMenuEnded: { [weak self] in self?.activateIfKeptOpen() },
                onLayout: { [weak self] in self?.syncHeight() }
            )
            .environment(store)

            hosting.rootView = AnyView(root)
            hosting.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
            hosting.safeAreaRegions = []
            panel.contentViewController = hosting
        }
        screenForClamp = button.window?.screen ?? NSScreen.main
        positionInitially(relativeTo: button)
        installMonitors()
        panel.makeKeyAndOrderFront(nil)
        onShown()
        DispatchQueue.main.async { [weak self] in
            self?.syncHeight()
        }
    }

    func dismissForSettings() {
        panel?.ordersOutUntilShown = true
        close()
    }

    func close() {
        if Self.shortcutTarget === self { Self.shortcutTarget = nil }
        guard isVisible else { return }
        removeMonitors()
        panel?.orderOut(nil)
        onHidden()
    }

    private func ensurePanel() -> CodesKeyPanel {
        if let panel { return panel }
        let panel = CodesKeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: CodesPanelMetrics.width, height: 280),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // `.popUpMenu` is the menu-tracking level and swallows clicks for the whole system.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.animationBehavior = .none
        panel.title = String(localized: "2FA")
        panel.delegate = self
        self.panel = panel
        return panel
    }

    private func positionInitially(relativeTo button: NSView) {
        guard let panel, let window = button.window else { return }
        let width = CodesPanelMetrics.width(editing: state.showsEditor)
        let buttonScreen = window.convertToScreen(button.convert(button.bounds, to: nil))
        var x = buttonScreen.midX - width / 2
        if let visible = screenForClamp?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - width - 8)
        }
        pinnedTop = buttonScreen.minY - 6
        let height = panel.frame.height
        applyFrame(
            NSRect(x: x, y: pinnedTop - height, width: width, height: height),
            on: panel
        )
    }

    private func syncHeight() {
        guard let panel, panel.isVisible, !panel.ordersOutUntilShown, !isSyncingHeight else { return }
        isSyncingHeight = true
        defer { isSyncingHeight = false }

        let width = CodesPanelMetrics.width(editing: state.showsEditor)
        let estimate = fallbackHeight()
        let visibleLimit = (screenForClamp?.visibleFrame.height ?? 800) - 16
        let raw: CGFloat
        if state.openedID == nil, !state.showsEditor {
            // Never measure the full account list — with thousands of rows sizeThatFits stalls hard.
            raw = estimate
        } else {
            hosting.view.layoutSubtreeIfNeeded()
            let fitted = hosting.sizeThatFits(in: NSSize(width: width, height: 2400))
            let measured = fitted.height
            raw = (measured.isFinite && measured > 80 && measured < estimate + 48) ? measured : estimate
        }
        let height = min(raw, visibleLimit)
        var frame = panel.frame
        guard abs(frame.height - height) > 0.5 || abs(frame.width - width) > 0.5 else {
            panel.invalidateShadow()
            return
        }
        let midX = frame.midX
        frame.size = NSSize(width: width, height: height)
        frame.origin.x = midX - width / 2
        frame.origin.y = pinnedTop - height
        if let visible = screenForClamp?.visibleFrame {
            frame.origin.x = min(max(frame.origin.x, visible.minX + 8), visible.maxX - width - 8)
            if frame.minY < visible.minY + 8 {
                frame.origin.y = visible.minY + 8
            }
        }
        applyFrame(frame, on: panel)
        panel.invalidateShadow()
    }

    /// Keeps the panel from being resized by a symbol swap (copy checkmark). AppKit
    /// would otherwise grow the window from the bottom and the whole popup jumps.
    private func applyFrame(_ frame: NSRect, on panel: NSPanel) {
        panel.contentMinSize = NSSize(width: 0, height: 0)
        panel.contentMaxSize = NSSize(width: 10_000, height: 10_000)
        panel.setFrame(frame, display: true)
        panel.contentMinSize = frame.size
        panel.contentMaxSize = frame.size
    }

    private func fallbackHeight() -> CGFloat {
        if state.showsEditor {
            return CodesPanelMetrics.editHeight
        }
        if state.openedID != nil {
            return CodesPanelMetrics.detailHeight
        }
        let list: CGFloat
        if state.filtered.isEmpty {
            list = CodesPanelMetrics.emptyListHeight
        } else {
            let rows = min(CGFloat(state.filtered.count), CodesPanelMetrics.maxRows)
            list = rows * CodesPanelMetrics.rowHeight
        }
        return CodesPanelMetrics.chrome + list
    }

    private func openedItem() -> LaunchItem? {
        guard let openedID = state.openedID else { return nil }
        return state.store?.items.first { $0.id == openedID }
    }

    private func installMonitors() {
        removeMonitors()
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            self?.handle(event) ?? event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            self?.closeIfClickOutside()
        }
    }

    private func removeMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        if menuLock.isShowing || NSApp.modalWindow != nil { return event }
        switch event.type {
        case .keyDown:
            return handleKey(event)
        case .leftMouseDown:
            if event.modifierFlags.contains(.control), let row = rowMenus.row(for: event) {
                row.showMenu(with: event)
                return nil
            }
            closeIfClickOutside()
            return event
        case .rightMouseDown:
            if let row = rowMenus.row(for: event) {
                row.showMenu(with: event)
                return nil
            }
            closeIfClickOutside()
            return event
        default:
            return event
        }
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard panel?.isKeyWindow == true else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), !flags.contains(.shift), !flags.contains(.option), !flags.contains(.control) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case ",":
                NotificationCenter.default.post(name: NSApplication.openSettingsShortcut, object: nil)
                return nil
            case "q":
                NSApp.terminate(nil)
                return nil
            case "a":
                if panel?.firstResponder is NSText {
                    return performTextAction(#selector(NSText.selectAll(_:))) ? nil : event
                }
                selectAllInSearch()
                return nil
            case "c":
                return performTextAction(#selector(NSText.copy(_:))) ? nil : event
            case "x":
                return performTextAction(#selector(NSText.cut(_:))) ? nil : event
            case "v":
                return performTextAction(#selector(NSText.paste(_:))) ? nil : event
            default:
                return event
            }
        }
        guard flags.isEmpty || flags == .numericPad || flags == .function else { return event }
        switch event.keyCode {
        case 53:
            if state.showsEditor {
                if state.leaveGate.confirm() {
                    state.isEditing = false
                    state.isAdding = false
                }
                return nil
            }
            if state.openedID != nil {
                state.openedID = nil
                return nil
            }
            close()
            return nil
        case 36, 76:
            if state.showsEditor { return event }
            if let opened = openedItem() {
                if state.store?.currentCode(for: opened) != nil {
                    state.markCopied(opened.id)
                    onCopy(opened)
                }
                return nil
            }
            if let item = state.itemToCommit() {
                state.openedID = item.id
            }
            return nil
        case 125:
            guard state.openedID == nil, !state.isAdding else { return nil }
            state.move(by: 1)
            return nil
        case 126:
            guard state.openedID == nil, !state.isAdding else { return nil }
            state.move(by: -1)
            return nil
        default:
            return event
        }
    }

    private func closeIfClickOutside() {
        guard isVisible, !menuLock.isShowing, let panel else { return }
        if NSApp.modalWindow != nil || panel.attachedSheet != nil { return }
        let point = NSEvent.mouseLocation
        if let buttonRect = statusButtonScreenRect(), buttonRect.contains(point) { return }
        if panel.frame.contains(point) { return }
        if NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && $0.frame.contains(point) }) {
            return
        }
        if CodesPanelPreferences.keepOpen {
            return
        }
        close()
    }

    private func selectAllInSearch() {
        guard let panel else { return }
        if let editor = panel.firstResponder as? NSText {
            editor.selectAll(nil)
            return
        }
        guard let field = searchFields.field else { return }
        field.activateForInput()
        field.currentEditor()?.selectAll(nil)
    }

    private func performTextAction(_ selector: Selector) -> Bool {
        guard let responder = panel?.firstResponder, responder.responds(to: selector) else { return false }
        _ = responder.perform(selector, with: nil)
        return true
    }

    private func activateIfKeptOpen() {
        guard isVisible, CodesPanelPreferences.keepOpen, !menuLock.isShowing, NSApp.modalWindow == nil, let panel else { return }
        panel.orderFrontRegardless()
    }

    private func handleMenuChoice(_ invocation: MenuInvocation) {
        let opensSettings = invocation.action == #selector(ContextMenuActions.openSettings(_:))
        if opensSettings {
            AppLock.beginSettingsTransition()
        }
        if invocation.closesPanel {
            close()
        }
        guard let target = invocation.target else {
            if opensSettings { AppLock.endSettingsTransition() }
            return
        }
        _ = target.perform(invocation.action, with: nil)
        if opensSettings {
            AppLock.endSettingsTransition()
        }
    }
}

private enum CodesPanelMetrics {
    static let width: CGFloat = 332
    static let editWidth: CGFloat = 400
    static let rowHeight: CGFloat = 56
    static let maxRows: CGFloat = 6
    static let emptyListHeight: CGFloat = 92
    static let chrome: CGFloat = 12 + 36 + 10 + 12
    static let detailHeight: CGFloat = 360
    static let editHeight: CGFloat = 640

    static func width(editing: Bool) -> CGFloat {
        editing ? editWidth : width
    }
}

private final class CodesKeyPanel: NSPanel {
    /// Set while Settings is opening so AppKit cannot put this panel back on screen.
    var ordersOutUntilShown = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if ordersOutUntilShown, place != .out { return }
        super.order(place, relativeTo: otherWin)
    }

    override func orderFrontRegardless() {
        if ordersOutUntilShown { return }
        super.orderFrontRegardless()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        if ordersOutUntilShown { return }
        super.makeKeyAndOrderFront(sender)
    }
}

private struct CodesPanelView: View {
    @Bindable var state: CodesPanelState
    @Environment(LaunchItemStore.self) private var store
    var menuLock: MenuInteractionLock
    var rowMenus: RowMenuRegistry
    var searchFields: SearchFieldRegistry
    var makeMenu: () -> NSMenu
    var onCopy: (LaunchItem) -> Void
    var onCopyUsername: (LaunchItem) -> Void
    var onCopyPassword: (LaunchItem) -> Void
    var onMenuChoice: (MenuInvocation) -> Void
    var onMenuEnded: () -> Void
    var onLayout: () -> Void

    @State private var searchFocused = false
    @State private var hoveredID: UUID?

    private var filtered: [LaunchItem] {
        _ = store.items
        _ = state.activeQuery
        return state.filtered
    }

    private var listHeight: CGFloat {
        if filtered.isEmpty { return CodesPanelMetrics.emptyListHeight }
        return min(CGFloat(filtered.count), CodesPanelMetrics.maxRows) * CodesPanelMetrics.rowHeight
    }

    private var trimmedQuery: String {
        state.activeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var openedItem: LaunchItem? {
        guard let openedID = state.openedID else { return nil }
        return store.items.first { $0.id == openedID }
    }

    var body: some View {
        panelChrome
            .onAppear {
                DispatchQueue.main.async {
                    onLayout()
                }
            }
            .onChange(of: state.query) { _, _ in
                state.scheduleFilterUpdate()
            }
            .onChange(of: listHeight) { _, _ in
                onLayout()
            }
            .onChange(of: state.openedID) { _, id in
                handleOpenedIDChange(id)
            }
        .onChange(of: state.isEditing) { _, _ in
            DispatchQueue.main.async {
                onLayout()
            }
        }
        .onChange(of: state.isAdding) { _, _ in
            DispatchQueue.main.async {
                onLayout()
            }
        }
            .onChange(of: state.isSearching) { _, searching in
                handleSearchingChange(searching)
            }
            .onChange(of: store.items.map(\.id)) { _, ids in
                handleStoredIDsChange(ids)
            }
    }

    private var panelChrome: some View {
        panelContent
            .padding(12)
            .frame(width: CodesPanelMetrics.width(editing: state.showsEditor))
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var panelContent: some View {
        if state.isAdding {
            PanelAddAccountView(state: state)
        } else if let item = openedItem {
            accountDetail(item)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                header
                list
            }
        }
    }

    private func accountDetail(_ item: LaunchItem) -> some View {
        AccountDetailView(
            item: item,
            copied: state.copiedID == item.id,
            usernameCopied: state.usernameCopiedID == item.id,
            passwordCopied: state.passwordCopiedID == item.id,
            isEditing: Binding(
                get: { state.isEditing },
                set: { state.isEditing = $0 }
            ),
            onBack: {
                if state.isEditing {
                    guard state.leaveGate.confirm() else { return }
                    state.isEditing = false
                } else {
                    state.openedID = nil
                }
            },
            onCopy: {
                guard store.currentCode(for: item) != nil else { return }
                onCopy(item)
            },
            onCopyUsername: {
                guard item.username?.isEmpty == false else { return }
                onCopyUsername(item)
            },
            onCopyPassword: {
                guard item.password?.isEmpty == false else { return }
                onCopyPassword(item)
            },
            leaveGate: state.leaveGate,
            onSave: { store.update($0) },
            onDelete: {
                guard store.remove(item) else { return }
                state.isEditing = false
            }
        )
    }

    private func handleOpenedIDChange(_ id: UUID?) {
        if id == nil { state.isEditing = false }
        DispatchQueue.main.async {
            onLayout()
        }
    }

    private func handleSearchingChange(_ searching: Bool) {
        DispatchQueue.main.async {
            if searching {
                searchFields.field?.activateForInput()
            }
            onLayout()
        }
    }

    private func handleStoredIDsChange(_ ids: [UUID]) {
        if let openedID = state.openedID, !ids.contains(openedID) {
            state.openedID = nil
            state.isEditing = false
        }
        state.reconcileToVisibleRows()
        onLayout()
    }

    private var header: some View {
        HStack(spacing: 8) {
            if state.isSearching {
                searchField
            } else {
                CircleIconButton(systemName: "magnifyingglass", help: String(localized: "Search")) {
                    state.isSearching = true
                }
                Spacer(minLength: 8)
                CircleIconButton(systemName: "plus", help: String(localized: "Add Item")) {
                    state.openedID = nil
                    state.isEditing = false
                    state.isAdding = true
                }
                CodesContextMenuButton(
                    menuLock: menuLock,
                    makeMenu: makeMenu,
                    onChoice: onMenuChoice,
                    onMenuEnded: onMenuEnded
                )
                .frame(width: 28, height: 28)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            PanelSearchField(text: $state.query, isFocused: $searchFocused, registry: searchFields)
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
            Button(action: closeSearch) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Clear"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 28)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded {
            searchFields.field?.activateForInput()
        })
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    searchFocused ? Color.accentColor : Color.primary.opacity(0.16),
                    lineWidth: searchFocused ? 3 : 1
                )
        }
    }

    private func closeSearch() {
        searchFields.field?.stringValue = ""
        state.clearFilter()
        state.isSearching = false
        searchFocused = false
        searchFields.field?.window?.makeFirstResponder(nil)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if filtered.isEmpty {
                    Group {
                        if store.items.isEmpty {
                            Button(String(localized: "Add")) {
                                state.openedID = nil
                                state.isEditing = false
                                state.isAdding = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        } else {
                            Text("No Results")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: listHeight, alignment: .center)
                } else {
                    LazyVStack(spacing: 0, pinnedViews: []) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                            AccountListRow(
                                item: item,
                                showsDivider: index < filtered.count - 1
                                    && hoveredID != item.id
                                    && hoveredID != filtered[index + 1].id,
                                copied: state.copiedID == item.id,
                                menuLock: menuLock,
                                rowMenus: rowMenus,
                                onOpen: { state.openedID = item.id },
                                onEdit: {
                                    state.isAdding = false
                                    state.openedID = item.id
                                    state.isEditing = true
                                },
                                onDelete: { _ = store.remove(item) },
                                onCopy: {
                                    guard store.currentCode(for: item) != nil else { return }
                                    onCopy(item)
                                },
                                onCopyUsername: {
                                    guard item.username?.isEmpty == false else { return }
                                    onCopyUsername(item)
                                },
                                onCopyPassword: {
                                    guard item.password?.isEmpty == false else { return }
                                    onCopyPassword(item)
                                },
                                onOpenPage: {
                                    let raw = item.url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                    guard !raw.isEmpty else { return }
                                    openWebsite(raw)
                                },
                                onMenuEnded: onMenuEnded,
                                onHover: { inside in
                                    if inside {
                                        hoveredID = item.id
                                    } else if hoveredID == item.id {
                                        hoveredID = nil
                                    }
                                }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .frame(height: listHeight)
            .onChange(of: state.selectionScrollNonce) { _, _ in
                guard let id = state.selection else { return }
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

}

private struct AccountListRow: View {
    @Environment(LaunchItemStore.self) private var store
    let item: LaunchItem
    var showsDivider: Bool
    var copied: Bool
    var menuLock: MenuInteractionLock
    var rowMenus: RowMenuRegistry
    var onOpen: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void
    var onCopy: () -> Void
    var onCopyUsername: () -> Void
    var onCopyPassword: () -> Void
    var onOpenPage: () -> Void
    var onMenuEnded: () -> Void
    var onHover: (Bool) -> Void
    @State private var isHovered = false

    private var canCopy: Bool { store.currentCode(for: item) != nil }
    private var showsCopy: Bool { isHovered || copied }

    private var website: String? {
        let trimmed = item.url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    ZStack {
                        if isHovered && canCopy {
                            TOTPCountdownRing(lineWidth: 3.2)
                                .frame(width: 18, height: 18)
                        } else {
                            Image(nsImage: ListIconCache.image(for: item, size: 32))
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 32, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .frame(width: 32, height: 32)

                    Text(item.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(String(localized: "Open"))
            .accessibilityLabel(item.name)
            .accessibilityHint(String(localized: "Open"))

            if let website {
                Button {
                    openWebsite(website)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isHovered ? 1 : 0)
                .allowsHitTesting(isHovered)
                .accessibilityHidden(!isHovered)
                .help(website)
                .accessibilityLabel(website)
            }

            Button {
                guard canCopy else { return }
                onCopy()
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(copied ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .frame(width: 16, height: 16)
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canCopy)
            .opacity(showsCopy ? (canCopy ? 1 : 0.35) : 0)
            .allowsHitTesting(showsCopy && canCopy)
            .accessibilityHidden(!showsCopy)
            .help(String(localized: "Copy Code"))
            .accessibilityLabel(String(localized: "Copy Code"))

            Button(action: onOpen) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider()
                    .padding(.leading, 54)
            }
        }
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            }
        }
        .background {
            GeometryReader { geo in
                RowMenuCatcher(
                    size: geo.size,
                    registry: rowMenus,
                    menuLock: menuLock,
                    canCopyUsername: item.username?.isEmpty == false,
                    canCopyCode: canCopy,
                    canCopyPassword: item.password?.isEmpty == false,
                    canOpenPage: website != nil,
                    onEdit: onEdit,
                    onDelete: onDelete,
                    onCopyUsername: onCopyUsername,
                    onCopyCode: onCopy,
                    onCopyPassword: onCopyPassword,
                    onOpenPage: onOpenPage,
                    onMenuEnded: onMenuEnded
                )
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .onHover { inside in
            isHovered = inside
            onHover(inside)
        }
    }
}

private struct RowMenuCatcher: NSViewRepresentable {
    var size: CGSize
    var registry: RowMenuRegistry
    var menuLock: MenuInteractionLock
    var canCopyUsername: Bool
    var canCopyCode: Bool
    var canCopyPassword: Bool
    var canOpenPage: Bool
    var onEdit: () -> Void
    var onDelete: () -> Void
    var onCopyUsername: () -> Void
    var onCopyCode: () -> Void
    var onCopyPassword: () -> Void
    var onOpenPage: () -> Void
    var onMenuEnded: () -> Void

    func makeNSView(context: Context) -> RowMenuTarget {
        let view = RowMenuTarget()
        registry.add(view)
        apply(view)
        return view
    }

    func updateNSView(_ view: RowMenuTarget, context: Context) {
        registry.add(view)
        apply(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RowMenuTarget, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    private func apply(_ view: RowMenuTarget) {
        if view.frame.size != size {
            view.setFrameSize(size)
        }
        view.registry = registry
        view.menuLock = menuLock
        view.canCopyUsername = canCopyUsername
        view.canCopyCode = canCopyCode
        view.canCopyPassword = canCopyPassword
        view.canOpenPage = canOpenPage
        view.onEdit = onEdit
        view.onDelete = onDelete
        view.onCopyUsername = onCopyUsername
        view.onCopyCode = onCopyCode
        view.onCopyPassword = onCopyPassword
        view.onOpenPage = onOpenPage
        view.onMenuEnded = onMenuEnded
    }
}

final class RowMenuTarget: NSView {
    var registry: RowMenuRegistry?
    var menuLock: MenuInteractionLock?
    var canCopyUsername = false
    var canCopyCode = false
    var canCopyPassword = false
    var canOpenPage = false
    var onEdit: () -> Void = {}
    var onDelete: () -> Void = {}
    var onCopyUsername: () -> Void = {}
    var onCopyCode: () -> Void = {}
    var onCopyPassword: () -> Void = {}
    var onOpenPage: () -> Void = {}
    var onMenuEnded: () -> Void = {}
    private var choice = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func contains(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, bounds.width > 1, bounds.height > 1 else { return false }
        return bounds.contains(convert(event.locationInWindow, from: nil))
    }

    func containsScreenPoint(_ point: NSPoint) -> Bool {
        guard let window, bounds.width > 1, bounds.height > 1 else { return false }
        return window.convertToScreen(convert(bounds, to: nil)).contains(point)
    }

    func showMenu(with event: NSEvent) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(item(String(localized: "Copy Username"), tag: 2, enabled: canCopyUsername))
        menu.addItem(item(String(localized: "Copy Code"), tag: 3, enabled: canCopyCode))
        menu.addItem(item(String(localized: "Copy Password"), tag: 4, enabled: canCopyPassword))
        menu.addItem(item(String(localized: "Open Page"), tag: 6, enabled: canOpenPage))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Edit"), tag: 1, enabled: true))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Delete"), tag: 5, enabled: true))

        choice = 0
        self.menu = menu
        menuLock?.isShowing = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        menuLock?.isShowing = false
        switch choice {
        case 1: onEdit()
        case 2: onCopyUsername()
        case 3: onCopyCode()
        case 4: onCopyPassword()
        case 5: onDelete()
        case 6: onOpenPage()
        default: break
        }
        onMenuEnded()
    }

    private func item(_ title: String, tag: Int, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.tag = tag
        item.isEnabled = enabled
        return item
    }

    @objc private func pick(_ sender: NSMenuItem) {
        choice = sender.tag
    }
}

private func openWebsite(_ raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let destination: URL?
    if let parsed = URL(string: trimmed), parsed.scheme != nil {
        destination = parsed
    } else {
        destination = URL(string: "https://\(trimmed)")
    }
    guard let destination else { return }
    NSWorkspace.shared.open(destination)
}

/// Same ring as the menu-bar icon: stroke grows clockwise from 12 o’clock, the gap is the time left in the 30s window.
private struct TOTPCountdownRing: View {
    var isActive = true
    var lineWidth: CGFloat = 1.8

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { context in
            ring(at: context.date)
        }
        .accessibilityHidden(true)
    }

    private func ring(at date: Date) -> some View {
        let elapsed = CGFloat(max(0, min(1, 1 - TOTP.progress(at: date))))
        return ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.22), lineWidth: lineWidth)
            if elapsed > 0.001 {
                Circle()
                    .trim(from: 0, to: elapsed)
                    .stroke(Color.primary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .padding(lineWidth / 2)
    }
}

private func formattedTOTP(for item: LaunchItem, at date: Date) -> String {
    guard let code = TOTP.code(for: item.secret, at: date) else { return "—" }
    guard code.count > 3 else { return code }
    let split = code.index(code.startIndex, offsetBy: 3)
    return "\(code[..<split]) \(code[split...])"
}

private struct PanelAddAccountView: View {
    @Environment(LaunchItemStore.self) private var store
    @Bindable var state: CodesPanelState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                CircleIconButton(systemName: "chevron.left", help: String(localized: "Back")) {
                    guard state.leaveGate.confirm() else { return }
                    state.isAdding = false
                }
                Spacer(minLength: 8)
            }

            ItemEditorView(
                session: .add,
                embedded: true,
                leaveGate: state.leaveGate,
                onSave: { item in
                    store.add(item)
                },
                onFinish: { state.isAdding = false }
            )
        }
    }
}

private struct AccountDetailView: View {
    let item: LaunchItem
    var copied: Bool
    var usernameCopied: Bool
    var passwordCopied: Bool
    @Binding var isEditing: Bool
    var onBack: () -> Void
    var onCopy: () -> Void
    var onCopyUsername: () -> Void
    var onCopyPassword: () -> Void
    var leaveGate: EditorLeaveGate
    var onSave: (LaunchItem) -> Void
    var onDelete: () -> Void

    @State private var editorBar = EditorBar()
    @State private var editorBarToken = 0

    var body: some View {
        let _ = installEditorBar()
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                CircleIconButton(systemName: "chevron.left", help: String(localized: "Back"), action: onBack)
                Spacer(minLength: 8)
                if isEditing {
                    let _ = editorBarToken
                    if editorBar.hasDelete {
                        CircleIconButton(systemName: "trash", help: String(localized: "Delete")) {
                            editorBar.performDelete()
                        }
                    }
                } else {
                    CircleIconButton(systemName: "pencil", help: String(localized: "Edit")) {
                        isEditing = true
                    }
                }
            }

            if isEditing {
                ItemEditorView(
                    session: .edit(item),
                    embedded: true,
                    bar: editorBar,
                    leaveGate: leaveGate,
                    onSave: onSave,
                    onFinish: { isEditing = false },
                    onDelete: onDelete
                )
            } else {
                detailSummary
            }
        }
    }

    private func installEditorBar() {
        editorBar.onUpdate = { editorBarToken += 1 }
    }

    private var detailSummary: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                Image(nsImage: ListIconCache.image(for: item, size: 48))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text(item.name)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            let hasCode = TOTP.isValidSecret(item.secret)
            let hasUsername = item.username?.isEmpty == false
            let hasPassword = item.password?.isEmpty == false
            let hasURL = item.url?.isEmpty == false

            if hasCode || hasUsername || hasPassword || hasURL {
                VStack(spacing: 0) {
                    if hasCode {
                        Button(action: onCopy) {
                            HStack(spacing: 8) {
                                Text("Code")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary)
                                TOTPCountdownRing()
                                    .frame(width: 14, height: 14)
                                Spacer(minLength: 8)
                                TimelineView(.periodic(from: .now, by: 1)) { context in
                                    Text(formattedTOTP(for: item, at: context.date))
                                        .font(.system(size: 13, weight: .regular, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(copied ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                    .frame(width: 16, height: 16)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Copy Code"))
                        .accessibilityLabel(String(localized: "Copy Code"))
                    }

                    if let username = item.username, !username.isEmpty {
                        if hasCode {
                            Divider().padding(.leading, 12)
                        }
                        usernameRow(username)
                    }

                    if hasPassword {
                        if hasCode || hasUsername {
                            Divider().padding(.leading, 12)
                        }
                        passwordRow
                    }

                    if let url = item.url, !url.isEmpty {
                        if hasCode || hasUsername || hasPassword {
                            Divider().padding(.leading, 12)
                        }
                        detailLink(url)
                    }
                }
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let notes = item.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Notes")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(notes)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                }
            }
        }
    }

    private func usernameRow(_ username: String) -> some View {
        Button(action: onCopyUsername) {
            HStack(spacing: 8) {
                Text("Username")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(username)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: usernameCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(usernameCopied ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .frame(width: 16, height: 16)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Copy Username"))
        .accessibilityLabel(String(localized: "Copy Username"))
    }

    private var passwordRow: some View {
        Button(action: onCopyPassword) {
            HStack(spacing: 8) {
                Text("Password")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(verbatim: String(repeating: "•", count: 8))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Image(systemName: passwordCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(passwordCopied ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .frame(width: 16, height: 16)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Copy Password"))
        .accessibilityLabel(String(localized: "Copy Password"))
    }

    private func detailLink(_ url: String) -> some View {
        Button {
            guard let destination = websiteURL(from: url) else { return }
            NSWorkspace.shared.open(destination)
        } label: {
            HStack(spacing: 8) {
                Text("URL")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(url)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(websiteURL(from: url) == nil)
        .accessibilityLabel(String(localized: "URL"))
    }

    private func websiteURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil {
            return url
        }
        return URL(string: "https://\(trimmed)")
    }
}

private struct CodesContextMenuButton: NSViewRepresentable {
    var menuLock: MenuInteractionLock
    var makeMenu: () -> NSMenu
    var onChoice: (MenuInvocation) -> Void
    var onMenuEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(menuLock: menuLock, makeMenu: makeMenu, onChoice: onChoice, onMenuEnded: onMenuEnded)
    }

    func makeNSView(context: Context) -> OutlineIconButton {
        let button = OutlineIconButton()
        button.toolTip = String(localized: "Menu")
        button.setAccessibilityLabel(String(localized: "Menu"))
        wire(button, coordinator: context.coordinator)
        return button
    }

    func updateNSView(_ button: OutlineIconButton, context: Context) {
        context.coordinator.makeMenu = makeMenu
        context.coordinator.onChoice = onChoice
        context.coordinator.onMenuEnded = onMenuEnded
        wire(button, coordinator: context.coordinator)
    }

    private func wire(_ button: OutlineIconButton, coordinator: Coordinator) {
        button.onClick = { [weak button, weak coordinator] in
            guard let button else { return }
            coordinator?.popMenu(from: button)
        }
    }

    final class Coordinator: NSObject {
        var menuLock: MenuInteractionLock
        var makeMenu: () -> NSMenu
        var onChoice: (MenuInvocation) -> Void
        var onMenuEnded: () -> Void
        private var chosen: MenuInvocation?

        init(
            menuLock: MenuInteractionLock,
            makeMenu: @escaping () -> NSMenu,
            onChoice: @escaping (MenuInvocation) -> Void,
            onMenuEnded: @escaping () -> Void
        ) {
            self.menuLock = menuLock
            self.makeMenu = makeMenu
            self.onChoice = onChoice
            self.onMenuEnded = onMenuEnded
        }

        func popMenu(from view: NSView) {
            let menu = makeMenu()
            chosen = nil
            for item in menu.items {
                guard let action = item.action, let target = item.target as? NSObject else { continue }
                let closes = Self.closingSelectors.contains(NSStringFromSelector(action))
                item.representedObject = MenuInvocation(target: target, action: action, closesPanel: closes)
                item.target = self
                item.action = #selector(pick(_:))
            }

            menuLock.isShowing = true
            if let window = view.window {
                let buttonScreen = window.convertToScreen(view.convert(view.bounds, to: nil))
                let menuWidth = max(menu.size.width, 180)
                var x = buttonScreen.maxX - menuWidth
                let y = buttonScreen.minY - 2
                if let visible = window.screen?.visibleFrame {
                    x = min(max(x, visible.minX + 4), visible.maxX - menuWidth - 4)
                }
                menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: nil)
            } else {
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
            menuLock.isShowing = false
            if let chosen {
                let choice = chosen
                self.chosen = nil
                onChoice(choice)
            }
            onMenuEnded()
        }

        @objc private func pick(_ sender: NSMenuItem) {
            chosen = sender.representedObject as? MenuInvocation
        }

        private static let closingSelectors: Set<String> = [
            NSStringFromSelector(#selector(ContextMenuActions.openSettings(_:))),
            NSStringFromSelector(#selector(ContextMenuActions.openSupport(_:))),
            NSStringFromSelector(#selector(ContextMenuActions.openMoreApps(_:))),
            NSStringFromSelector(#selector(ContextMenuActions.quit(_:)))
        ]
    }
}

private extension NSView {
    /// SF Symbols marked as templates stay black in a custom `draw`. Palette `labelColor`
    /// resolves inside the view appearance, so the glyph stays visible in Dark Mode.
    func drawAdaptiveSymbol(
        _ name: String,
        in bounds: NSRect,
        pointSize: CGFloat,
        weight: NSFont.Weight
    ) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.labelColor]))
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else { return }
            let size = image.size
            let rect = NSRect(
                x: bounds.midX - size.width / 2,
                y: bounds.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        }
    }
}

private struct CircleIconButton: View {
    var systemName: String
    var help: String
    var disabled = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(disabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(disabled ? 0.04 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

private final class OutlineIconButton: NSView {
    var onClick: () -> Void = {}

    override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            circle.fill()
        }
        drawAdaptiveSymbol("ellipsis", in: bounds, pointSize: 13, weight: .semibold)
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }
}

private struct PanelSearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var registry: SearchFieldRegistry

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isFocused: $isFocused)
    }

    func makeNSView(context: Context) -> SelectableSearchField {
        let field = SelectableSearchField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = String(localized: "Search")
        field.lineBreakMode = .byClipping
        field.maximumNumberOfLines = 1
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.onFocusChange = { focused in
            context.coordinator.isFocused.wrappedValue = focused
        }
        registry.field = field
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: SelectableSearchField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.isFocused = $isFocused
        registry.field = field
        if field.stringValue != text, field.currentEditor() == nil {
            field.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var isFocused: Binding<Bool>
        weak var field: NSTextField?

        init(text: Binding<String>, isFocused: Binding<Bool>) {
            self.text = text
            self.isFocused = isFocused
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            isFocused.wrappedValue = true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            isFocused.wrappedValue = false
        }
    }
}

private final class SelectableSearchField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?
    /// Stays false until the user clicks the field or explicitly asks to edit it (Cmd+A).
    private var allowsFocus = false

    override var acceptsFirstResponder: Bool { allowsFocus }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func activateForInput() {
        allowsFocus = true
        guard let window else { return }
        if window.firstResponder === self || window.firstResponder === currentEditor() { return }
        window.makeFirstResponder(self)
    }

    override func mouseDown(with event: NSEvent) {
        allowsFocus = true
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        guard allowsFocus else { return false }
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        allowsFocus = false
        onFocusChange?(false)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard flags == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a":
            guard allowsFocus else { return true }
            currentEditor()?.selectAll(nil)
            return true
        case "c":
            guard let editor = currentEditor(), editor.selectedRange.length > 0 else { return true }
            editor.copy(nil)
            return true
        case "x":
            guard let editor = currentEditor(), editor.selectedRange.length > 0 else { return true }
            editor.cut(nil)
            return true
        case "v":
            currentEditor()?.paste(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}
