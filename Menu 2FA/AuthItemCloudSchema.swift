//
//  AuthItemCloudSchema.swift
//  Menu 2FA
//

import Foundation

struct AuthItemRecord: Codable, Equatable {
    var id: UUID
    var name: String
    var secret: String
    var iconData: Data?
    var emoji: String?
    var url: String?
    var urlIconData: Data?
    var username: String?
    var password: String?
    var notes: String?
    /// Older cloud payloads omitted these keys. A pull must not wipe local values.
    var keepsLocalUsername = false
    var keepsLocalPassword = false
    var keepsLocalNotes = false

    init(_ item: LaunchItem) {
        id = item.id
        name = item.name
        secret = item.secret
        iconData = item.iconData
        emoji = item.emoji
        url = item.url
        urlIconData = item.urlIconData
        username = item.username
        password = item.password
        notes = item.notes
    }

    func asLaunchItem() -> LaunchItem {
        LaunchItem(
            id: id,
            name: name,
            secret: secret,
            iconData: iconData,
            emoji: emoji,
            url: url,
            urlIconData: urlIconData,
            username: username,
            password: password,
            notes: notes
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, secret, iconData, emoji, url, urlIconData, username, password, notes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        secret = try container.decode(String.self, forKey: .secret)
        iconData = try container.decodeIfPresent(Data.self, forKey: .iconData)
        emoji = try container.decodeIfPresent(String.self, forKey: .emoji)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        urlIconData = try container.decodeIfPresent(Data.self, forKey: .urlIconData)
        keepsLocalUsername = !container.contains(.username)
        keepsLocalPassword = !container.contains(.password)
        keepsLocalNotes = !container.contains(.notes)
        username = try container.decodeIfPresent(String.self, forKey: .username)
        password = try container.decodeIfPresent(String.self, forKey: .password)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(secret, forKey: .secret)
        try container.encodeIfPresent(iconData, forKey: .iconData)
        try container.encodeIfPresent(emoji, forKey: .emoji)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encodeIfPresent(urlIconData, forKey: .urlIconData)
        try container.encode(username, forKey: .username)
        try container.encode(password, forKey: .password)
        try container.encode(notes, forKey: .notes)
    }

    static func == (lhs: AuthItemRecord, rhs: AuthItemRecord) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.secret == rhs.secret
            && lhs.iconData == rhs.iconData
            && lhs.emoji == rhs.emoji
            && lhs.url == rhs.url
            && lhs.urlIconData == rhs.urlIconData
            && lhs.username == rhs.username
            && lhs.password == rhs.password
            && lhs.notes == rhs.notes
    }
}

struct AuthItemCloudSchema: Codable, Equatable {
    static let currentVersion = 1

    var version: Int
    var updatedAt: Date
    var items: [AuthItemRecord]

    init(items: [LaunchItem], updatedAt: Date = Date()) {
        version = Self.currentVersion
        self.updatedAt = updatedAt
        self.items = items.map(AuthItemRecord.init)
    }

    static func materialize(
        _ records: [AuthItemRecord],
        onto local: [LaunchItem],
        keepUnmatched: Bool
    ) -> [LaunchItem] {
        var used = Set<UUID>()
        var result: [LaunchItem] = []

        for record in records {
            if let existing = local.first(where: { $0.id == record.id && !used.contains($0.id) }) {
                used.insert(existing.id)
                var merged = record.asLaunchItem()
                if merged.iconData == nil { merged.iconData = existing.iconData }
                if merged.urlIconData == nil { merged.urlIconData = existing.urlIconData }
                if record.keepsLocalUsername { merged.username = existing.username }
                if record.keepsLocalPassword { merged.password = existing.password }
                if record.keepsLocalNotes { merged.notes = existing.notes }
                result.append(merged)
            } else {
                result.append(record.asLaunchItem())
                used.insert(record.id)
            }
        }

        guard keepUnmatched else { return result }

        for item in local where !used.contains(item.id) {
            result.append(item)
        }
        return result
    }
}
