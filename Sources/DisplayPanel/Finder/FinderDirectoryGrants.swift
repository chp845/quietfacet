import Foundation

@MainActor
enum FinderDirectoryGrants {
    private static let key = "QuietFacet.FinderFolderBookmarks"

    static func remember(_ directory: URL) throws {
        let data = try directory.bookmarkData(options: [.withSecurityScope],
                                              includingResourceValuesForKeys: nil, relativeTo: nil)
        var items = stored
        items[directory.standardizedFileURL.path] = data
        UserDefaults.standard.set(items, forKey: key)
    }

    static func remove(_ directory: URL) {
        var items = stored
        items[directory.standardizedFileURL.path] = nil
        UserDefaults.standard.set(items, forKey: key)
    }

    static func openScope(for directory: URL, authorizedFolders: [URL]) -> URL? {
        let items = stored
        for candidate in authorizedFolders.sorted(by: { $0.path.count > $1.path.count }) {
            let saved = candidate.standardizedFileURL.path
            guard let data = items[saved] else { continue }
            var stale = false
            guard let root = try? URL(resolvingBookmarkData: data,
                                      options: [.withSecurityScope, .withoutUI],
                                      relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            let path = root.resolvingSymlinksInPath().standardizedFileURL.path
            guard directory.path == path || directory.path.hasPrefix(path == "/" ? "/" : path + "/"),
                  root.startAccessingSecurityScopedResource() else { continue }
            if stale {
                if let replacement = try? root.bookmarkData(options: [.withSecurityScope],
                                                             includingResourceValuesForKeys: nil, relativeTo: nil) {
                    var updated = stored
                    updated[saved] = replacement
                    UserDefaults.standard.set(updated, forKey: key)
                }
            }
            return root
        }
        return nil
    }

    private static var stored: [String: Data] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
    }
}
