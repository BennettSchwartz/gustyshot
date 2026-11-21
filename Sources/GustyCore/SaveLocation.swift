import Foundation

/// Where captures are saved.
///
/// The app is sandboxed. It may always write to `~/Pictures` (via the
/// `com.apple.security.assets.pictures.read-write` entitlement), so the default folder is
/// `~/Pictures/GustyShot`. Any other folder must be chosen by the user in an open panel; we keep
/// access across launches with a security-scoped bookmark.
public enum SaveLocation {
    /// The user's real home directory (not the sandbox container).
    public static var realHomeDirectory: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public static var defaultFolder: URL {
        realHomeDirectory.appendingPathComponent("Pictures/GustyShot", isDirectory: true)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var accessedURL: URL?

    /// The folder to save into right now. Resolves (and starts accessing) the user's custom folder
    /// if one is set and still reachable, otherwise falls back to the default. Creates the folder.
    public static func currentFolder() -> URL {
        let folder = customFolder() ?? defaultFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// True when the user picked a folder other than the default.
    public static var isCustom: Bool { UserDefaults.standard.data(forKey: Prefs.Key.saveFolderBookmark) != nil }

    /// Remembers a user-chosen folder (from `NSOpenPanel`). Call on the URL the panel returned.
    public static func setCustomFolder(_ url: URL) throws {
        let data: Data
        do {
            data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            // Non-sandboxed builds can't always make security-scoped bookmarks; a plain one works there.
            data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        UserDefaults.standard.set(data, forKey: Prefs.Key.saveFolderBookmark)
        lock.lock(); defer { lock.unlock() }
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
    }

    public static func resetToDefault() {
        UserDefaults.standard.removeObject(forKey: Prefs.Key.saveFolderBookmark)
        lock.lock(); defer { lock.unlock() }
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
    }

    /// Resolves the custom folder's bookmark and starts its security scope, without creating
    /// anything. Call at launch: until then, files saved there earlier (and listed in History)
    /// can't be read by the sandboxed app.
    public static func activateCustomFolder() {
        _ = customFolder()
    }

    private static func customFolder() -> URL? {
        lock.lock(); defer { lock.unlock() }
        if let url = accessedURL { return url }
        guard let data = UserDefaults.standard.data(forKey: Prefs.Key.saveFolderBookmark) else { return nil }
        var stale = false
        let url = (try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let url else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()   // held for the app's lifetime
        guard isUsableFolder(url) else {
            // Bookmarks follow the folder, so one moved to the Trash still resolves (into the
            // Trash). Use the default folder instead (Settings then says the chosen folder isn't
            // available) and try the bookmark again next time, e.g. once a drive is reconnected.
            if scoped { url.stopAccessingSecurityScopedResource() }
            return nil
        }
        if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: Prefs.Key.saveFolderBookmark)
        }
        accessedURL = url
        return url
    }

    /// True when `url` is an existing folder that isn't in a Trash (`~/.Trash`, or `.Trashes` on
    /// other volumes) — anything saved there would be deleted when the Trash is emptied.
    static func isUsableFolder(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        if components.contains(".Trash") || components.contains(".Trashes") { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// A short, human-friendly path for display, e.g. "~/Pictures/GustyShot".
    public static func displayPath(_ url: URL) -> String {
        let home = realHomeDirectory.path
        let p = url.path
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }
}
