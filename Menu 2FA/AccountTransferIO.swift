//
//  AccountTransferIO.swift
//  Menu 2FA
//

import AppKit
import Foundation

enum AccountTransferIO {
    static func exportCSVFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "2FA-\(formatter.string(from: date)).csv"
    }

    static func downloadsDirectory() throws -> URL {
        let url = try FileManager.default.url(
            for: .downloadsDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return url.resolvingSymlinksInPath()
    }

    @discardableResult
    static func exportCSV(items: [LaunchItem], to url: URL) throws -> URL {
        let csv = AccountCSVTransfer.exportCSV(items: items)
        let directory = url.deletingLastPathComponent()
        let startedFile = url.startAccessingSecurityScopedResource()
        let startedDirectory = directory.startAccessingSecurityScopedResource()
        defer {
            if startedFile { url.stopAccessingSecurityScopedResource() }
            if startedDirectory { directory.stopAccessingSecurityScopedResource() }
        }
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Used by the debug smoke test (sandbox Downloads entitlement).
    @discardableResult
    static func exportToDownloads(items: [LaunchItem], reveal: Bool = false) throws -> URL {
        let url = try downloadsDirectory().appendingPathComponent(exportCSVFilename())
        try exportCSV(items: items, to: url)
        if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([url.resolvingSymlinksInPath()])
        }
        return url.resolvingSymlinksInPath()
    }

    static func importFromFile(at url: URL, into store: LaunchItemStore) throws -> AccountCSVTransfer.ImportResult {
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started { url.stopAccessingSecurityScopedResource() }
        }

        let data = try Data(contentsOf: url)
        guard let text = decodeCSV(data) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let parsed = AccountCSVTransfer.parseCSV(text)
        guard !parsed.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return store.importAccounts(parsed)
    }

    private static func decodeCSV(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf16LittleEndian) { return text }
        if let text = String(data: data, encoding: .utf16BigEndian) { return text }
        if let text = String(data: data, encoding: .isoLatin1) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        return nil
    }
}
