//
//  ListIconCache.swift
//  Menu 2FA
//

import AppKit

/// Decoded/drawn list icons are expensive at scale; keep a small in-memory cache.
enum ListIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2_000
        return cache
    }()

    static func image(for item: LaunchItem, size: CGFloat) -> NSImage {
        let key = cacheKey(for: item, size: size)
        if let hit = cache.object(forKey: key) { return hit }
        let image = item.displayIcon(size: size)
        cache.setObject(image, forKey: key)
        return image
    }

    static func remove(id: UUID) {
        // Keys include size suffixes; drop both common sizes.
        for size in [32, 48, 64] as [CGFloat] {
            cache.removeObject(forKey: "\(id.uuidString)-\(Int(size))" as NSString)
        }
    }

    static func removeAll() {
        cache.removeAllObjects()
    }

    private static func cacheKey(for item: LaunchItem, size: CGFloat) -> NSString {
        // Bust when visual inputs change without holding image bytes in the key.
        let stamp = [
            item.id.uuidString,
            String(Int(size)),
            String(item.iconData?.count ?? -1),
            item.displayEmoji ?? "",
            String(item.urlIconData?.count ?? -1)
        ].joined(separator: "|")
        return stamp as NSString
    }
}
