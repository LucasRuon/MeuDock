import Foundation
import Testing
@testable import MeuDock

/// Fake Apple Dock: settings in a dictionary and the commands only recorded.
private final class FakeDock {
    let folder = TestFolder()
    var values: [String: Any]
    var commands: [[String]] = []

    init(_ values: [String: Any] = [:]) { self.values = values }

    var system: NativeDock.System {
        NativeDock.System(directory: folder.url, read: { self.values[$0] },
                          run: { path, args in self.commands.append([URL(fileURLWithPath: path).lastPathComponent] + args) })
    }
}

private let restart = ["killall", "Dock"]

@Suite struct NativeDockTests {
    @Test func hidesAndSavesWhatWasThere() {
        let dock = FakeDock()
        NativeDock.hide(dock.system)
        #expect(NativeDock.isHidden(dock.system))
        #expect(dock.commands == [["defaults", "write", "com.apple.dock", "autohide", "-bool", "true"],
                                  ["defaults", "write", "com.apple.dock", "autohide-delay", "-float", "1000"], restart])
    }

    @Test func restoreDeletesTheKeysThatDidNotExist() {
        let dock = FakeDock()
        NativeDock.hide(dock.system)
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(dock.commands == [["defaults", "delete", "com.apple.dock", "autohide"],
                                  ["defaults", "delete", "com.apple.dock", "autohide-delay"], restart])
        #expect(!NativeDock.isHidden(dock.system))
    }

    @Test func restoresThePreviousValues() {
        let dock = FakeDock(["autohide": false, "autohide-delay": 0.25])
        NativeDock.hide(dock.system)
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(dock.commands == [["defaults", "write", "com.apple.dock", "autohide", "-bool", "false"],
                                  ["defaults", "write", "com.apple.dock", "autohide-delay", "-float", "0.25"], restart])
    }

    /// Hiding again (reopening after a crash) doesn't write our state over the backup.
    @Test func secondTimeDoesNotOverwriteTheBackup() {
        let dock = FakeDock(["autohide": false])
        NativeDock.hide(dock.system)
        dock.values = ["autohide": true, "autohide-delay": 1000.0]
        NativeDock.hide(dock.system)
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(dock.commands.first == ["defaults", "write", "com.apple.dock", "autohide", "-bool", "false"])
        #expect(dock.commands[1] == ["defaults", "delete", "com.apple.dock", "autohide-delay"])
    }

    @Test func withoutBackupNothingChanges() {
        let dock = FakeDock()
        NativeDock.restore(dock.system)
        #expect(dock.commands.isEmpty)
    }

    @Test func unreadableBackupBringsBackAppleDefaults() {
        let dock = FakeDock()
        dock.folder.write(["{"], to: "native-dock-backup.json")
        NativeDock.restore(dock.system)
        #expect(dock.commands == [["defaults", "delete", "com.apple.dock", "autohide"],
                                  ["defaults", "delete", "com.apple.dock", "autohide-delay"], restart])
        #expect(!NativeDock.isHidden(dock.system))
    }

    @Test func ourOwnDelayIsNotSavedAsThePrevious() {
        let dock = FakeDock(["autohide": true, "autohide-delay": 1000.0])
        NativeDock.hide(dock.system)
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(dock.commands.first == ["defaults", "delete", "com.apple.dock", "autohide"])
    }

    @Test func doesNotHideWhenTheBackupCannotBeSaved() {
        let dock = FakeDock()
        let file = dock.folder.write(["x"], to: "file")
        var system = dock.system
        system.directory = file
        NativeDock.hide(system)
        #expect(dock.commands.isEmpty)
    }

    @Test func onlyTheCurrentOwnerRestores() {
        let dock = FakeDock()
        dock.folder.write([], to: "empty")
        try! Data("123".utf8).write(to: dock.folder.url.appendingPathComponent("native-dock-owner"))
        #expect(NativeDock.isOwner("123", dock.system))
        #expect(!NativeDock.isOwner("122", dock.system))
    }
}
