//
//  StatusItemController.swift
//  Menu 2FA
//

import AppKit
import QuartzCore

final class StatusItemController: NSObject {
    private let store: LaunchItemStore
    private let codesPanel = CodesPanelController()
    private var statusItem: NSStatusItem?
    private var isPresentingMenu = false
    private var isShowingCopyFeedback = false
    private var lockImage: NSImage?
    private var checkImage: NSImage?
    private var countdownView: CountdownRingView?
    private var openBackgroundView: StatusItemOpenBackground?
    private var copyCheckView: NSImageView?
    private var feedbackResetWorkItem: DispatchWorkItem?

    init(store: LaunchItemStore) {
        self.store = store
        super.init()
        codesPanel.onCopy = { [weak self] item in
            self?.copyAccount(item)
        }
        codesPanel.onCopyUsername = { [weak self] item in
            guard let username = item.username, !username.isEmpty else { return }
            Clipboard.copy(username)
            self?.showCopyFeedback(resumeCountdown: true)
        }
        codesPanel.onCopyPassword = { [weak self] item in
            guard let password = item.password, !password.isEmpty else { return }
            Clipboard.copy(password)
            self?.showCopyFeedback(resumeCountdown: true)
        }
        codesPanel.makeMenu = { [weak self] in
            self?.makeContextMenu() ?? NSMenu()
        }
        codesPanel.statusButtonScreenRect = { [weak self] in
            guard let button = self?.statusItem?.button else { return nil }
            return Self.screenRect(of: button)
        }
        codesPanel.onShown = { [weak self] in
            self?.setOpenBackground(true)
            self?.beginCountdown()
        }
        codesPanel.onHidden = { [weak self] in
            self?.setOpenBackground(false)
            self?.endCountdown()
            AppLock.endImmediateSession()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(closeCodesPanelForSettings),
            name: EditorWindowController.willShowNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openSettingsFromShortcut),
            name: NSApplication.openSettingsShortcut,
            object: nil
        )
    }

    @objc
    private func closeCodesPanelForSettings() {
        codesPanel.dismissForSettings()
    }

    @objc
    private func openSettingsFromShortcut() {
        AppLock.beginSettingsTransition()
        codesPanel.dismissForSettings()
        AppLock.openSettingsAfterKeyEvent()
        DispatchQueue.main.async {
            AppLock.endSettingsTransition()
        }
    }

    func install() {
        // Keep a strong reference first; some launch timing issues drop the item otherwise.
        // squareLength keeps the same slot as other menu-bar extras. The open highlight
        // is drawn in the status-item window, which is wider than the button.
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item

        guard let button = item.button else {
            // Retry once on the next turn if the status bar button is not ready yet.
            DispatchQueue.main.async { [weak self] in
                self?.configureStatusButton()
            }
            return
        }
        configure(button: button)
    }

    private func configureStatusButton() {
        guard let button = statusItem?.button else { return }
        configure(button: button)
    }

    private func configure(button: NSStatusBarButton) {
        lockImage = Self.menuBarSymbol("lock.fill", accessibilityDescription: String(localized: "2FA"))
        checkImage = Self.menuBarSymbol("checkmark", accessibilityDescription: String(localized: "Copied"))

        button.image = lockImage
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.toolTip = String(localized: "2FA")
        button.setAccessibilityTitle(String(localized: "2FA"))
        button.wantsLayer = true
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        button.action = #selector(handleClick(_:))
        button.target = self
    }

    func showSettings() {
        EditorWindowController.shared.show()
    }

    @objc
    private func handleClick(_ sender: NSStatusBarButton) {
        if isPresentingMenu { return }
        guard let event = NSApp.currentEvent else { return }

        cancelCopyFeedback(restoreKey: true)

        let isContextClick = event.type == .rightMouseDown || event.modifierFlags.contains(.control)

        if isContextClick {
            AppLock.beginSettingsTransition()
            codesPanel.close()
            presentMenu(makeContextMenu(), from: sender, showCountdown: false)
            AppLock.endSettingsTransition()
            if EditorWindowController.shared.windowForSessionCheck()?.isVisible != true, !AppLock.settingsOpenPending {
                AppLock.endImmediateSession()
            }
            return
        }

        if codesPanel.isVisible {
            codesPanel.close()
            return
        }

        let presentCodes = { [weak self] in
            guard let self, let button = self.statusItem?.button else { return }
            self.codesPanel.show(relativeTo: button, store: self.store)
        }

        if !AppLock.needsPrompt {
            presentCodes()
            return
        }

        isPresentingMenu = true
        AppLock.authorizeIfNeeded(reason: String(localized: "Authenticate to view your codes")) { [weak self] success in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isPresentingMenu = false
                guard success else { return }
                presentCodes()
            }
        }
    }

    private func copyAccount(_ item: LaunchItem) {
        guard store.copyCode(item) else { return }
        showCopyFeedback(resumeCountdown: true)
    }

    private static func screenRect(of button: NSView) -> NSRect? {
        guard let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func presentMenu(_ menu: NSMenu, from sender: NSStatusBarButton, showCountdown: Bool) {
        isPresentingMenu = true
        if showCountdown {
            beginCountdown()
        }
        statusItem?.menu = menu
        sender.performClick(nil)
        statusItem?.menu = nil
        endCountdown()
        isPresentingMenu = false
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ContextMenuRow.settings.menuItem())
        menu.addItem(ContextMenuRow.requireAuthentication.menuItem())
        menu.addItem(ContextMenuRow.launchAtLogin.menuItem())
        menu.addItem(ContextMenuRow.keepOpen.menuItem())
        menu.addItem(.separator())
        menu.addItem(ContextMenuRow.support.menuItem())
        menu.addItem(ContextMenuRow.moreApps.menuItem())
        menu.addItem(.separator())
        menu.addItem(ContextMenuRow.quit.menuItem())
        return menu
    }

    private func setOpenBackground(_ visible: Bool) {
        guard let button = statusItem?.button else { return }
        if visible {
            guard openBackgroundView == nil else { return }
            // The system selection fills the status-item window, not the smaller button.
            guard let content = button.window?.contentView else { return }
            let background = StatusItemOpenBackground(frame: content.bounds)
            background.appearance = button.effectiveAppearance
            background.autoresizingMask = [.width, .height]
            content.addSubview(background, positioned: .below, relativeTo: nil)
            openBackgroundView = background
            return
        }
        openBackgroundView?.removeFromSuperview()
        openBackgroundView = nil
    }

    /// Same visual size as the idle lock, centered in the button. The gray selection is wider than this.
    private func openSymbolFrame(in button: NSView) -> NSRect {
        let side: CGFloat = 16
        return NSRect(
            x: (button.bounds.width - side) / 2,
            y: (button.bounds.height - side) / 2,
            width: side,
            height: side
        )
    }

    private func beginCountdown() {
        guard let button = statusItem?.button else { return }
        removeCopyCheck()
        button.image = nil
        button.title = ""
        let ring = CountdownRingView(frame: openSymbolFrame(in: button))
        ring.appearance = button.effectiveAppearance
        ring.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        button.addSubview(ring)
        ring.start()
        countdownView = ring
    }

    private func endCountdown() {
        countdownView?.stop()
        countdownView?.removeFromSuperview()
        countdownView = nil
        if !isShowingCopyFeedback {
            restoreIdleAppearance()
        }
    }

    private func showCopyFeedback(resumeCountdown: Bool = false) {
        guard let button = statusItem?.button, let checkImage else {
            restoreIdleAppearance()
            return
        }

        countdownView?.stop()
        countdownView?.removeFromSuperview()
        countdownView = nil

        feedbackResetWorkItem?.cancel()
        isShowingCopyFeedback = true
        button.title = ""
        removeCopyCheck()
        if openBackgroundView == nil {
            button.image = checkImage
        } else {
            button.image = nil
            let icon = NSImageView(frame: openSymbolFrame(in: button))
            icon.image = checkImage
            icon.contentTintColor = .labelColor
            icon.appearance = button.effectiveAppearance
            icon.imageScaling = .scaleProportionallyDown
            icon.imageAlignment = .alignCenter
            icon.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
            button.addSubview(icon)
            copyCheckView = icon
        }

        if let layer = button.layer {
            layer.removeAnimation(forKey: "copyFeedbackPop")
            let pop = CABasicAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.72
            pop.toValue = 1
            pop.duration = 0.16
            pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(pop, forKey: "copyFeedbackPop")
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.isShowingCopyFeedback = false
            if resumeCountdown, self.codesPanel.isVisible {
                self.beginCountdown()
            } else {
                self.restoreIdleAppearance()
            }
            self.feedbackResetWorkItem = nil
        }
        feedbackResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func cancelCopyFeedback(restoreKey: Bool) {
        feedbackResetWorkItem?.cancel()
        feedbackResetWorkItem = nil
        isShowingCopyFeedback = false
        removeCopyCheck()
        statusItem?.button?.layer?.removeAnimation(forKey: "copyFeedbackPop")
        if restoreKey {
            restoreIdleAppearance()
        }
    }

    private func removeCopyCheck() {
        copyCheckView?.removeFromSuperview()
        copyCheckView = nil
    }

    /// Bitmap template so the status item tints the glyph for the menu bar.
    /// A configured SF Symbol often stays black in Dark Mode even with `isTemplate`.
    private static func menuBarSymbol(_ name: String, accessibilityDescription: String) -> NSImage? {
        let pointSize: CGFloat = 16
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.black]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(configuration) else { return nil }
        let size = symbol.size
        let image = NSImage(size: size)
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            image.lockFocus()
            symbol.draw(
                in: NSRect(origin: .zero, size: size),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            image.unlockFocus()
        }
        image.isTemplate = true
        return image
    }

    private func restoreIdleAppearance() {
        guard let button = statusItem?.button else { return }
        removeCopyCheck()
        button.image = lockImage
        button.title = ""
        button.imagePosition = .imageOnly
    }
}

private final class StatusItemOpenBackground: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Same capsule as other open menu-bar items: full window width, fully rounded ends.
        let rect = bounds.insetBy(dx: 1, dy: 4)
        let radius = rect.height / 2
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let fill = isDark
                ? NSColor.white.withAlphaComponent(0.16)
                : NSColor.black.withAlphaComponent(0.08)
            fill.setFill()
            path.fill()
        }
    }
}

private final class CountdownRingView: NSView {
    private var displayLink: CADisplayLink?
    private var timer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func start() {
        stop()
        needsDisplay = true

        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .eventTracking)
        link.add(to: .main, forMode: .common)
        displayLink = link

        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        timer?.invalidate()
        timer = nil
    }

    @objc
    private func tick() {
        needsDisplay = true
        displayIfNeeded()
    }

    override func draw(_ dirtyRect: NSRect) {
        let elapsed = CGFloat(max(0, min(1, 1 - TOTP.progress())))
        let inset = bounds.insetBy(dx: 1.2, dy: 1.2)
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        let radius = min(inset.width, inset.height) / 2

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = 1.8
            NSColor.labelColor.withAlphaComponent(0.22).setStroke()
            track.stroke()

            if elapsed > 0 {
                let sweep = NSBezierPath()
                sweep.appendArc(
                    withCenter: center,
                    radius: radius,
                    startAngle: 90,
                    endAngle: 90 - 360 * elapsed,
                    clockwise: true
                )
                sweep.lineWidth = 2
                sweep.lineCapStyle = .round
                NSColor.labelColor.setStroke()
                sweep.stroke()
            }
        }
    }
}
