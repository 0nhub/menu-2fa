//
//  AccountCSVTransfer.swift
//  Menu 2FA
//

import Foundation

enum AccountCSVTransfer {
    static let header = ["Title", "URL", "Username", "Password", "Notes", "OTPAuth"]

    struct ImportResult: Equatable {
        var added = 0
        var updated = 0
        var skipped = 0
    }

    static func exportCSV(items: [LaunchItem]) -> String {
        var lines = [encodeRow(header)]
        for item in items.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
            lines.append(encodeRow([
                item.name,
                item.url ?? "",
                item.username ?? "",
                item.password ?? "",
                item.notes ?? "",
                otpauthValue(for: item)
            ]))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func parseCSV(_ text: String) -> [LaunchItem] {
        let rows = CSVReader.rows(from: text)
        guard let first = rows.first else { return [] }

        let map = columnMap(for: first)
        let dataRows: [[String]]
        let activeMap: ColumnMap
        if map.isRecognized {
            dataRows = Array(rows.dropFirst())
            activeMap = map
        } else if first.count >= 4 {
            // No recognizable header: Apple order Title,URL,Username,Password,Notes,OTPAuth.
            dataRows = rows
            activeMap = .defaultOrder
        } else {
            return []
        }

        var items: [LaunchItem] = []
        items.reserveCapacity(dataRows.count)
        for row in dataRows {
            if let item = item(from: row, map: activeMap) {
                items.append(item)
            }
        }
        return items
    }

    private struct ColumnMap {
        var title = -1
        var url = -1
        var username = -1
        var password = -1
        var notes = -1
        var otpauth = -1

        var isRecognized: Bool {
            // Apple Passwords always has Title + Password (or OTPAuth). Require a real credential column.
            (title >= 0 || url >= 0) && (password >= 0 || username >= 0 || otpauth >= 0)
        }

        static let defaultOrder = ColumnMap(title: 0, url: 1, username: 2, password: 3, notes: 4, otpauth: 5)
    }

    private static func columnMap(for headerRow: [String]) -> ColumnMap {
        var map = ColumnMap()
        for (index, raw) in headerRow.enumerated() {
            switch normalizeHeader(raw) {
            case "title", "name", "label", "account", "titel", "nome", "nombre", "titre":
                if map.title < 0 { map.title = index }
            case "url", "website", "websiteaddress", "loginuri", "webseite", "adresse", "site", "uri", "link":
                if map.url < 0 { map.url = index }
            case "username", "user", "login", "accountname", "benutzername", "benutzer", "nutzername",
                 "utilisateur", "usuario", "nomeutente", "anwendername", "email", "e-mail", "mail":
                if map.username < 0 { map.username = index }
            case "password", "passwd", "pass", "passwort", "kennwort", "motdepasse", "contrasena", "senha", "password1":
                if map.password < 0 { map.password = index }
            case "notes", "note", "comment", "comments", "notizen", "notiz", "bemerkungen", "kommentar", "anmerkungen":
                if map.notes < 0 { map.notes = index }
            case "otpauth", "otp", "totp", "token", "secret", "onetimepassword", "onetimepasscode",
                 "verificationcode", "einmalcode", "einmalkennwort", "2fa", "twofactorsecret", "twofactor", "mfa":
                if map.otpauth < 0 { map.otpauth = index }
            default:
                break
            }
        }
        return map
    }

    private static func normalizeHeader(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            .lowercased()
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    private static func item(from row: [String], map: ColumnMap) -> LaunchItem? {
        func field(_ index: Int) -> String {
            guard index >= 0, index < row.count else { return "" }
            return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let url = field(map.url)
        let username = field(map.username)
        let password = field(map.password)
        let notes = field(map.notes)
        let otpRaw = field(map.otpauth)
        var title = field(map.title)

        // Skip a leftover header row if someone pasted without detection.
        let lowered = title.lowercased()
        if lowered == "title" || lowered == "titel",
           password.lowercased() == "password" || password.lowercased() == "passwort" {
            return nil
        }

        let secret = secret(from: otpRaw)
        if title.isEmpty, let inferred = TOTP.fields(from: otpRaw).title, !inferred.isEmpty {
            title = inferred
        }

        if title.isEmpty {
            if let host = URL(string: url.hasPrefix("http") ? url : "https://\(url)")?.host, !host.isEmpty {
                title = host
            } else if !username.isEmpty {
                title = username
            } else if !url.isEmpty {
                title = url
            } else if !notes.isEmpty {
                title = String(notes.prefix(40))
            }
        }

        let hasContent = !title.isEmpty
            || !url.isEmpty
            || !username.isEmpty
            || !password.isEmpty
            || !secret.isEmpty
            || !notes.isEmpty
        guard hasContent else { return nil }
        guard !title.isEmpty else { return nil }

        return LaunchItem(
            name: title,
            secret: secret,
            url: url.isEmpty ? nil : url,
            username: username.isEmpty ? nil : username,
            password: password.isEmpty ? nil : password,
            notes: notes.isEmpty ? nil : notes
        )
    }

    private static func secret(from otpRaw: String) -> String {
        let trimmed = otpRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let parsed = TOTP.fields(from: trimmed)
        if TOTP.isValidSecret(parsed.secret) {
            return parsed.secret
        }

        // Apple sometimes exports `otpauth://totp?secret=…` without a path slash.
        if trimmed.lowercased().hasPrefix("otpauth://") {
            if let secret = queryValue(named: "secret", in: trimmed), TOTP.isValidSecret(secret) {
                return TOTP.fields(from: secret).secret
            }
            return ""
        }

        if TOTP.isValidSecret(trimmed) {
            return TOTP.fields(from: trimmed).secret
        }
        return ""
    }

    private static func queryValue(named name: String, in raw: String) -> String? {
        guard let question = raw.firstIndex(of: "?") else { return nil }
        let query = raw[raw.index(after: question)...]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].lowercased() == name.lowercased() else { continue }
            return String(parts[1]).removingPercentEncoding ?? String(parts[1])
        }
        return nil
    }

    private static func otpauthValue(for item: LaunchItem) -> String {
        let secret = TOTP.fields(from: item.secret).secret
        guard TOTP.isValidSecret(secret) else { return "" }

        var components = URLComponents()
        components.scheme = "otpauth"
        components.host = "totp"
        let label = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty {
            let encoded = label.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? label
            components.percentEncodedPath = "/" + encoded
        }
        var query: [URLQueryItem] = [
            URLQueryItem(name: "secret", value: secret),
            URLQueryItem(name: "algorithm", value: "SHA1"),
            URLQueryItem(name: "digits", value: "6"),
            URLQueryItem(name: "period", value: "30")
        ]
        if !label.isEmpty {
            query.insert(URLQueryItem(name: "issuer", value: label), at: 1)
        }
        components.queryItems = query
        return components.string ?? "otpauth://totp?secret=\(secret)"
    }

    private static func encodeRow(_ fields: [String]) -> String {
        fields.map { field in
            if field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
                return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            return field
        }.joined(separator: ",")
    }
}

private enum CSVReader {
    static func rows(from text: String) -> [[String]] {
        var normalized = text
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        normalized = normalized.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let delimiter = detectDelimiter(in: normalized)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = normalized.startIndex

        while index < normalized.endIndex {
            let character = normalized[index]
            if inQuotes {
                if character == "\"" {
                    let next = normalized.index(after: index)
                    if next < normalized.endIndex, normalized[next] == "\"" {
                        field.append("\"")
                        index = next
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"" {
                inQuotes = true
            } else if character == delimiter {
                row.append(field)
                field = ""
            } else if character == "\n" {
                row.append(field)
                if row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    rows.append(row)
                }
                row = []
                field = ""
            } else {
                field.append(character)
            }
            index = normalized.index(after: index)
        }

        if inQuotes || !field.isEmpty || !row.isEmpty {
            row.append(field)
            if row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                rows.append(row)
            }
        }
        return rows
    }

    /// German Excel/Numbers often save Apple CSVs with `;`.
    private static func detectDelimiter(in text: String) -> Character {
        let firstLine = text.prefix(while: { $0 != "\n" })
        var comma = 0
        var semicolon = 0
        var tab = 0
        var inQuotes = false
        for character in firstLine {
            if character == "\"" {
                inQuotes.toggle()
                continue
            }
            guard !inQuotes else { continue }
            switch character {
            case ",": comma += 1
            case ";": semicolon += 1
            case "\t": tab += 1
            default: break
            }
        }
        if tab > comma, tab > semicolon { return "\t" }
        if semicolon > comma { return ";" }
        return ","
    }
}
