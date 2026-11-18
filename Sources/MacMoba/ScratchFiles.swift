// Temporary copies of remote files, and getting rid of them.
//
// Quick Look, Edit Locally and RDP file copies all download to the temp
// folder. Those are copies of files that live on servers — configs, keys,
// whatever was previewed — and they used to stay on this Mac until the system
// got round to clearing its temp folder, which can be weeks. Now each one is
// removed when its use ends, everything this run made is removed at quit, and
// leftovers from a run that crashed are swept at the next launch.

import Foundation

@MainActor
enum ScratchFiles {
    /// Names this app gives its temp items, for recognising leftovers.
    private static let prefixes = ["macmoba-ql-", "macmoba-edit-", "MacMoba-RDP-", "mm-paste-"]
    private static var made: Set<URL> = []

    /// A fresh private folder under the temp directory, remembered for cleanup.
    static func makeDirectory(prefix: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        made.insert(url)
        return url
    }

    /// Remember a folder made elsewhere so quitting removes it too.
    static func adopt(_ url: URL) { made.insert(url) }

    static func remove(_ url: URL) {
        made.remove(url)
        try? FileManager.default.removeItem(at: url)
    }

    /// At quit: everything this run made.
    static func removeAll() {
        for url in made { try? FileManager.default.removeItem(at: url) }
        made.removeAll()
    }

    /// At launch: what an earlier run left behind. Only items a day old or
    /// more, so a second copy of the app starting up cannot pull files out
    /// from under the first.
    static func sweepLeftovers(now: Date = Date()) {
        let temp = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: temp, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items where prefixes.contains(where: item.lastPathComponent.hasPrefix) {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) > 24 * 3600 {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }
}
