import Foundation

/// The test's own settings suite. The name is a path, and the file goes into the temporary folder
/// instead of `~/Library/Preferences`.
final class TestDefaults {
    private let folder = TestFolder()
    let store: UserDefaults
    let name: String

    init() {
        name = folder.url.appendingPathComponent("settings").path
        store = UserDefaults(suiteName: name)!
    }

    deinit { store.removePersistentDomain(forName: name) }
}

/// Temporary test folder, deleted at the end.
final class TestFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MeuDockTests-" + UUID().uuidString, isDirectory: true)

    init() { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ lines: [String], to path: String) -> URL {
        let file = url.appendingPathComponent(path)
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return file
    }
}

func object(_ json: String) -> [String: Any] {
    try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
}
