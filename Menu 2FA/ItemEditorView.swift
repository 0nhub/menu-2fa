//
//  ItemEditorView.swift
//  Menu 2FA
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ItemEditorSession: Identifiable {
    case add
    case edit(LaunchItem)

    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let item): return item.id.uuidString
        }
    }
}

final class EditorBar {
    var hasDelete = false
    var performDelete: () -> Void = {}
    var onUpdate: () -> Void = {}
}

struct ItemEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let session: ItemEditorSession
    var embedded = false
    var bar: EditorBar?
    var leaveGate: EditorLeaveGate?
    let onSave: (LaunchItem) -> Void
    var onFinish: (() -> Void)?
    var onDelete: (() -> Void)?

    @State private var name: String
    @State private var secret: String
    @State private var username: String
    @State private var password: String
    @State private var notes: String
    @State private var iconData: Data?
    @State private var emoji: String
    @State private var iconURL: String
    @State private var urlIconData: Data?
    @State private var isDropTargeted = false
    @State private var isFetchingIcon = false
    @State private var iconFetchFailed = false
    @State private var iconFetchTask: Task<Void, Never>?
    @State private var iconFetchGeneration = 0
    @State private var isCameraScannerPresented = false
    @State private var isCapturingScreen = false
    @State private var qrImportError: String?
    @State private var autosaveTask: Task<Void, Never>?

    init(
        session: ItemEditorSession,
        embedded: Bool = false,
        bar: EditorBar? = nil,
        leaveGate: EditorLeaveGate? = nil,
        onSave: @escaping (LaunchItem) -> Void,
        onFinish: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.session = session
        self.embedded = embedded
        self.bar = bar
        self.leaveGate = leaveGate
        self.onSave = onSave
        self.onFinish = onFinish
        self.onDelete = onDelete

        switch session {
        case .add:
            _name = State(initialValue: "")
            _secret = State(initialValue: "")
            _username = State(initialValue: "")
            _password = State(initialValue: "")
            _notes = State(initialValue: "")
            _iconData = State(initialValue: nil)
            _emoji = State(initialValue: "")
            _iconURL = State(initialValue: "")
            _urlIconData = State(initialValue: nil)
        case .edit(let item):
            _name = State(initialValue: item.name)
            _secret = State(initialValue: item.secret)
            _username = State(initialValue: item.username ?? "")
            _password = State(initialValue: item.password ?? "")
            _notes = State(initialValue: item.notes ?? "")
            _iconData = State(initialValue: item.iconData)
            _emoji = State(initialValue: item.displayEmoji ?? "")
            _iconURL = State(initialValue: item.url ?? "")
            _urlIconData = State(initialValue: item.urlIconData)
        }
    }

    private var isNew: Bool {
        if case .add = session { return true }
        return false
    }

    private var canSave: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        return trimmedSecret.isEmpty || TOTP.isValidSecret(secret)
    }

    private var previewItem: LaunchItem {
        LaunchItem(
            name: name.isEmpty ? " " : name,
            secret: "JBSWY3DPEHPK3PXP",
            iconData: iconData,
            emoji: emoji,
            url: iconURL,
            urlIconData: urlIconData
        )
    }

    private var hasCustomOverride: Bool {
        iconData != nil || !emoji.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !embedded {
                Text(isNew ? "Add Item" : "Edit")
                    .font(.headline)
            }

            HStack(alignment: .center, spacing: 14) {
                iconPreview
                    .onDrop(of: [.image, .fileURL], isTargeted: $isDropTargeted, perform: handleDrop)

                HStack(spacing: 8) {
                    Button("Image", action: chooseIcon)
                    EmojiIconButton {
                        applyPickedEmoji($0)
                    }
                    .fixedSize()

                    if hasCustomOverride {
                        Button("Remove") {
                            iconData = nil
                            emoji = ""
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("URL")
                EditorFieldChrome {
                    EditorTextField(text: $iconURL, style: .plain)
                }
                .onChange(of: iconURL) { _, newValue in
                    scheduleIconFetch(from: newValue)
                }
                if isFetchingIcon {
                    Text("Fetching icon…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if iconFetchFailed {
                    Text("Couldn’t load an icon from that URL.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Title")
                EditorFieldChrome {
                    EditorTextField(text: $name, style: .plain)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Token")
                EditorFieldChrome(trailingPadding: 5) {
                    HStack(spacing: 4) {
                        EditorTextField(text: $secret, style: .plain, monospaced: true)

                        Menu {
                            Button {
                                isCameraScannerPresented = true
                            } label: {
                                Label("Camera", systemImage: "camera")
                            }

                            Button {
                                importQRCodeImage()
                            } label: {
                                Label("Choose Image", systemImage: "photo")
                            }

                            Button {
                                captureScreenForQRCode()
                            } label: {
                                Label("Select Screen Area", systemImage: "viewfinder")
                            }
                        } label: {
                            if isCapturingScreen {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 18, height: 18)
                            } else {
                                Image(systemName: "qrcode.viewfinder")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18, height: 18)
                                    .contentShape(Rectangle())
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Scan QR Code")
                        .disabled(isCapturingScreen)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Username")
                EditorFieldChrome {
                    EditorTextField(text: $username, style: .plain)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Password")
                EditorFieldChrome {
                    EditorTextField(text: $password, style: .plain)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Notes")
                EditorFieldChrome {
                    EditorTextField(text: $notes, style: .plain, wraps: true)
                        .frame(minHeight: 72, alignment: .topLeading)
                }
            }

            if bar == nil {
                HStack {
                    Spacer()
                    if embedded, onDelete != nil {
                        Button("Delete", role: .destructive) {
                            onDelete?()
                        }
                    } else {
                        Button("Cancel") {
                            iconFetchTask?.cancel()
                            if let leaveGate, !leaveGate.confirm() { return }
                            finish()
                        }
                        .keyboardShortcut(embedded ? nil : .cancelAction)
                    }

                    Button(isNew && !embedded ? "Add" : "Save") {
                        save()
                    }
                    .keyboardShortcut(embedded ? nil : .defaultAction)
                    .disabled(!canSave)
                }
            }
        }
        .padding(embedded ? 0 : 20)
        .frame(maxWidth: embedded ? .infinity : nil, alignment: .leading)
        .frame(width: embedded ? nil : 400)
        .onChange(of: secret) { _, newValue in
            applySuggestedTitleIfNeeded(from: newValue)
        }
        .transaction { $0.animation = nil }
        .background {
            EditorOutsideClick()
        }
        .onAppear {
            publishLeave()
            publishBar()
        }
        .onChange(of: editSnapshot) { _, _ in
            publishLeave()
            publishBar()
            scheduleAutosave()
        }
        .onDisappear {
            iconFetchTask?.cancel()
            autosaveTask?.cancel()
            flushAutosave()
            leaveGate?.confirm = { true }
        }
        .sheet(isPresented: $isCameraScannerPresented) {
            QRCameraScannerView(onValue: applyQRCodeValue)
        }
        .alert(
            "Couldn’t Import QR Code",
            isPresented: Binding(
                get: { qrImportError != nil },
                set: { if !$0 { qrImportError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(qrImportError ?? "")
        }
    }

    @ViewBuilder
    private var iconPreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.quaternary.opacity(0.28))

            Image(nsImage: previewItem.displayIcon(size: 64))
                .resizable()
                .interpolation(.high)
                .scaledToFill()

            if isFetchingIcon && !hasCustomOverride {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isDropTargeted ? Color.accentColor : .clear, lineWidth: 2)
        }
    }

    private func applyPickedEmoji(_ picked: String) {
        emoji = picked
        iconData = nil
    }

    private func applySuggestedTitleIfNeeded(from raw: String) {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let title = TOTP.fields(from: raw).title {
            name = title
        }
    }

    private func importQRCodeImage() {
        guard let value = QRCodeImporter.chooseImage() else {
            qrImportError = String(localized: "No QR code was found in that image.")
            return
        }
        applyQRCodeValue(value)
    }

    private func captureScreenForQRCode() {
        isCapturingScreen = true
        QRScreenRegionPicker.begin { result in
            isCapturingScreen = false
            switch result {
            case .success(let value):
                applyQRCodeValue(value)
            case .failure(let error):
                qrImportError = error.localizedDescription
            case nil:
                break
            }
        }
    }

    private func applyQRCodeValue(_ rawValue: String) {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TOTP.isSupportedQRCodePayload(value) else {
            qrImportError = String(localized: "The QR code does not contain a supported TOTP token.")
            return
        }
        let parsed = TOTP.fields(from: value)
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let title = parsed.title {
            name = title
        }
        secret = parsed.secret
    }

    private func scheduleIconFetch(from raw: String) {
        iconFetchTask?.cancel()
        iconFetchFailed = false

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, IconURLFetcher.normalizedURL(from: trimmed) != nil else {
            isFetchingIcon = false
            iconFetchFailed = false
            urlIconData = nil
            return
        }

        iconFetchGeneration += 1
        let generation = iconFetchGeneration
        isFetchingIcon = true

        iconFetchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, generation == iconFetchGeneration else { return }

            let data = await IconURLFetcher.fetchIcon(from: trimmed)
            guard !Task.isCancelled, generation == iconFetchGeneration else { return }

            await MainActor.run {
                isFetchingIcon = false
                if let data {
                    urlIconData = data
                    iconFetchFailed = false
                } else {
                    urlIconData = nil
                    iconFetchFailed = true
                }
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        if let provider = providers.first(where: { $0.canLoadObject(ofClass: NSImage.self) }) {
            _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                guard let image = object as? NSImage else { return }
                applyDroppedImage(image)
            }
            return true
        }

        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let value = item as? URL {
                    url = value
                } else if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = nil
                }
                guard let url else { return }
                let started = url.startAccessingSecurityScopedResource()
                defer {
                    if started {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                guard let image = NSImage(contentsOf: url) else { return }
                applyDroppedImage(image)
            }
            return true
        }

        return false
    }

    private func applyDroppedImage(_ image: NSImage) {
        let data = Self.pngData(from: Self.resized(image, to: 256))
        DispatchQueue.main.async {
            iconData = data
            emoji = ""
        }
    }

    private func chooseIcon() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .tiff, .gif, .icns, .image]
        panel.prompt = String(localized: "Add")
        panel.title = String(localized: "Choose Image")

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let image = NSImage(contentsOf: url) else { return }
        iconData = Self.pngData(from: Self.resized(image, to: 256))
        emoji = ""
    }

    private var autosavesEdits: Bool {
        embedded && !isNew
    }

    private func scheduleAutosave() {
        guard autosavesEdits else { return }
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            persist(close: false)
        }
    }

    private func flushAutosave() {
        guard autosavesEdits else { return }
        autosaveTask?.cancel()
        persist(close: false)
    }

    private func save() {
        persist(close: true)
    }

    private func persist(close: Bool) {
        iconFetchTask?.cancel()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = TOTP.fields(from: secret)
        let storedSecret: String
        if trimmedSecret.isEmpty {
            storedSecret = ""
        } else if TOTP.isValidSecret(parsed.secret) {
            storedSecret = parsed.secret
        } else {
            return
        }
        guard !trimmedName.isEmpty else { return }

        let id: UUID
        if case .edit(let item) = session {
            id = item.id
        } else {
            id = UUID()
        }

        onSave(
            LaunchItem(
                id: id,
                name: trimmedName,
                secret: storedSecret,
                iconData: iconData,
                emoji: emoji,
                url: iconURL,
                urlIconData: urlIconData,
                username: username,
                password: password,
                notes: notes
            )
        )
        if close {
            finish()
        }
    }

    private var hasUnsavedChanges: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = iconURL.trimmingCharacters(in: .whitespacesAndNewlines)
        switch session {
        case .add:
            return !trimmedName.isEmpty
                || !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || iconData != nil
                || !emoji.isEmpty
                || !trimmedURL.isEmpty
                || urlIconData != nil
        case .edit(let item):
            return trimmedName != item.name
                || secret != item.secret
                || username.trimmingCharacters(in: .whitespacesAndNewlines) != (item.username ?? "")
                || password.trimmingCharacters(in: .whitespacesAndNewlines) != (item.password ?? "")
                || notes.trimmingCharacters(in: .whitespacesAndNewlines) != (item.notes ?? "")
                || iconData != item.iconData
                || LaunchItem.normalizedEmoji(emoji) != item.displayEmoji
                || trimmedURL != (item.url ?? "")
                || urlIconData != item.urlIconData
        }
    }

    private var editSnapshot: Int {
        var hasher = Hasher()
        hasher.combine(name)
        hasher.combine(secret)
        hasher.combine(username)
        hasher.combine(password)
        hasher.combine(notes)
        hasher.combine(emoji)
        hasher.combine(iconURL)
        hasher.combine(iconData)
        hasher.combine(urlIconData)
        return hasher.finalize()
    }

    private func publishBar() {
        guard let bar else { return }
        bar.hasDelete = onDelete != nil
        bar.performDelete = { self.onDelete?() }
        bar.onUpdate()
    }

    private func publishLeave() {
        guard let leaveGate else { return }
        if autosavesEdits {
            // Edits persist as you type — going back never discards.
            leaveGate.confirm = { [self] in
                flushAutosave()
                return true
            }
            return
        }
        let dirty = hasUnsavedChanges
        leaveGate.confirm = {
            guard dirty else { return true }
            return Self.confirmDiscard()
        }
    }

    private static func confirmDiscard() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Discard your changes and go back?")
        alert.addButton(withTitle: String(localized: "Discard"))
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        let hostLevel = NSApp.keyWindow?.level ?? .normal
        if hostLevel > .modalPanel {
            alert.window.level = NSWindow.Level(rawValue: hostLevel.rawValue + 1)
        }
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func finish() {
        if let onFinish {
            onFinish()
        } else {
            dismiss()
        }
    }

    private static func resized(_ image: NSImage, to maxEdge: CGFloat) -> NSImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxEdge, longest > 0 else { return image }

        let scale = maxEdge / longest
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let output = NSImage(size: size)
        output.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: size))
        output.unlockFocus()
        return output
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }
}

private struct EmojiIconButton: NSViewRepresentable {
    var onPick: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeNSView(context: Context) -> EmojiIconNSButton {
        let button = EmojiIconNSButton()
        button.coordinator = context.coordinator
        return button
    }

    func updateNSView(_ button: EmojiIconNSButton, context: Context) {
        context.coordinator.onPick = onPick
        button.coordinator = context.coordinator
    }

    final class Coordinator {
        var onPick: (String) -> Void
        init(onPick: @escaping (String) -> Void) {
            self.onPick = onPick
        }
    }
}

private final class EmojiIconNSButton: NSButton {
    var coordinator: EmojiIconButton.Coordinator?
    private let sink = EmojiInputSink()

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        title = String(localized: "Emoji")
        target = self
        action = #selector(openPalette)
        sink.isHidden = true
        sink.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        addSubview(sink)
        sink.onInsert = { [weak self] value in
            self?.coordinator?.onPick(value)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: max(size.width, 72), height: size.height)
    }

    @objc
    private func openPalette() {
        window?.endEditing(for: nil)
        window?.makeFirstResponder(sink)
        NSApp.orderFrontCharacterPalette(sink)
    }
}

private enum EditorTextFieldStyle {
    case rounded
    case plain
}

private struct EditorFieldChrome<Content: View>: View {
    var trailingPadding: CGFloat = 7
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.leading, 8)
            .padding(.trailing, trailingPadding)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
    }
}

/// Plain AppKit field: no focus ring, no SwiftUI focus animation.
private struct EditorTextField: NSViewRepresentable {
    @Binding var text: String
    var style: EditorTextFieldStyle = .plain
    var wraps = false
    var monospaced = false

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.font = monospaced
            ? .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            : .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = wraps ? .byWordWrapping : .byClipping
        field.maximumNumberOfLines = wraps ? 0 : 1
        field.cell?.wraps = wraps
        field.cell?.isScrollable = !wraps
        field.cell?.usesSingleLineMode = !wraps
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if wraps {
            field.setContentHuggingPriority(.defaultLow, for: .vertical)
        }
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text, field.currentEditor() == nil {
            field.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        weak var field: NSTextField?

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

/// After a click finishes, drop the highlight only when the click missed every input.
private struct EditorOutsideClick: NSViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.start()
        let view = NSView(frame: .zero)
        view.isHidden = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        private var monitor: Any?

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                // Never clear focus during mouseDown — that blocks selecting the field.
                let location = event.locationInWindow
                let window = event.window
                DispatchQueue.main.async {
                    self?.finishClick(in: window, at: location)
                }
                return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func finishClick(in window: NSWindow?, at location: NSPoint) {
            guard let window, let content = window.contentView else { return }
            if Self.editableFieldContains(content, windowPoint: location) { return }
            window.endEditing(for: nil)
            window.makeFirstResponder(nil)
        }

        private static func editableFieldContains(_ root: NSView, windowPoint: NSPoint) -> Bool {
            if let field = root as? NSTextField, field.isEditable {
                return root.convert(root.bounds, to: nil).contains(windowPoint)
            }
            if root is NSTextView {
                return root.convert(root.bounds, to: nil).contains(windowPoint)
            }
            for child in root.subviews where editableFieldContains(child, windowPoint: windowPoint) {
                return true
            }
            return false
        }
    }
}

private final class EmojiInputSink: NSTextView {
    var onInsert: ((String) -> Void)?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        isEditable = true
        isSelectable = true
        isRichText = false
        drawsBackground = false
    }

    convenience init() {
        self.init(frame: NSRect(x: 0, y: 0, width: 1, height: 1), textContainer: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let raw: String
        if let string = insertString as? String {
            raw = string
        } else if let attributed = insertString as? NSAttributedString {
            raw = attributed.string
        } else {
            return
        }
        string = ""
        if let emoji = LaunchItem.normalizedEmoji(raw) {
            onInsert?(emoji)
        }
    }
}
