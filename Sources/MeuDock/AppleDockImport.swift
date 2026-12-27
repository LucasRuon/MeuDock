import Foundation

/// Reads the apps and folders from Apple's Dock to build MeuDock on first run.
enum AppleDockImport {
    static func read() -> (apps: [URL], folders: [URL]) {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        let apps = urls(CFPreferencesCopyAppValue("persistent-apps" as CFString, domain))
            .filter { $0.pathExtension == "app" }
        let folders = urls(CFPreferencesCopyAppValue("persistent-others" as CFString, domain))
            .filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
                    && url.pathExtension != "app"
            }
        var result = (apps: apps, folders: folders)
        if result.folders.isEmpty {
            let downloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
            result.folders = [downloads]
        }
        return result
    }

    private static func urls(_ value: Any?) -> [URL] {
        guard let tiles = value as? [[String: Any]] else { return [] }
        return tiles.compactMap { tile in
            guard let data = tile["tile-data"] as? [String: Any],
                  let file = data["file-data"] as? [String: Any],
                  let string = file["_CFURLString"] as? String else { return nil }
            let url = string.hasPrefix("file://") ? URL(string: string) : URL(fileURLWithPath: string)
            guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url.standardizedFileURL
        }
    }
}
