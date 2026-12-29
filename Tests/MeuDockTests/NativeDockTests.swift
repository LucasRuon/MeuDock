import AppKit
import Foundation
import Testing
@testable import MeuDock

/// Fake Apple Dock: settings in a dictionary, including writes and deletes.
private final class FakeDock {
    let folder = TestFolder()
    var values: [String: Any]
    var commands: [[String]] = []
    var failedKey: String?
    var backupURL: URL { folder.url.appendingPathComponent("native-dock-backup.json") }
    var restarts: Int { commands.filter { $0 == restart }.count }
    func saved() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: backupURL)) as! [String: Any]
    }
    func run(_ path: String, _ args: [String]) {
        commands.append([URL(fileURLWithPath: path).lastPathComponent] + args)
        guard path == "/usr/bin/defaults", args.count >= 3 else { return }
        let key = args[2]
        guard key != failedKey else { return }
        if args[0] == "delete" { values[key] = nil; return }
        switch args[3] {
        case "-bool": values[key] = args[4] == "true"
        case "-float": values[key] = Float(args[4])
        case "-int": values[key] = Int(args[4])
        default: values[key] = args[4]
        }
    }

    init(_ values: [String: Any] = [:]) { self.values = values }

    var system: NativeDock.System {
        NativeDock.System(directory: folder.url, read: { self.values[$0] },
                          run: { self.run($0, $1) })
    }
}

private let restart = ["killall", "Dock"]

@Suite struct NativeDockTests {
    @Test func hidesAndSavesWhatWasThere() {
        let dock = FakeDock()
        NativeDock.hide(dock.system)
        #expect(NativeDock.isHidden(dock.system))
        #expect(dock.commands == [["defaults", "write", "com.apple.dock", "autohide", "-bool", "true"],
                                  ["defaults", "write", "com.apple.dock", "autohide-delay", "-float", "1000"],
                                  ["defaults", "write", "com.apple.dock", "tilesize", "-int", "6"],
                                  ["defaults", "write", "com.apple.dock", "magnification", "-bool", "false"],
                                  ["defaults", "write", "com.apple.dock", "orientation", "-string", "bottom"], restart])
    }

    @Test func restoreDeletesTheKeysThatDidNotExist() {
        let dock = FakeDock()
        NativeDock.hide(dock.system)
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(dock.commands == [["defaults", "delete", "com.apple.dock", "autohide"],
                                  ["defaults", "delete", "com.apple.dock", "autohide-delay"],
                                  ["defaults", "delete", "com.apple.dock", "tilesize"],
                                  ["defaults", "delete", "com.apple.dock", "magnification"],
                                  ["defaults", "delete", "com.apple.dock", "orientation"], restart])
        #expect(!NativeDock.isHidden(dock.system))
    }

    @Test func restoresThePreviousValues() {
        let dock = FakeDock(["autohide": false, "autohide-delay": 0.25, "tilesize": 26, "magnification": true])
        NativeDock.hide(dock.system)
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(dock.commands == [["defaults", "write", "com.apple.dock", "autohide", "-bool", "false"],
                                  ["defaults", "write", "com.apple.dock", "autohide-delay", "-float", "0.25"],
                                  ["defaults", "write", "com.apple.dock", "tilesize", "-float", "26.0"],
                                  ["defaults", "write", "com.apple.dock", "magnification", "-bool", "true"],
                                  ["defaults", "delete", "com.apple.dock", "orientation"], restart])
        #expect(!NativeDock.isHidden(dock.system))
        #expect((dock.values["tilesize"] as? NSNumber)?.intValue == 26)
        #expect(dock.values["magnification"] as? Bool == true)
        #expect(dock.values["orientation"] == nil)
        #expect(dock.values["autohide"] as? Bool == false)
        #expect((dock.values["autohide-delay"] as? NSNumber)?.floatValue == 0.25)
    }

    /// Hiding again (reopening after a crash) doesn't write our state over the backup.
    @Test func secondTimeDoesNotOverwriteTheBackup() {
        let dock = FakeDock(["autohide": false, "tilesize": 26])
        NativeDock.hide(dock.system)
        let original = try! Data(contentsOf: dock.backupURL)
        NativeDock.hide(dock.system)
        #expect(try! Data(contentsOf: dock.backupURL) == original)
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect((dock.values["tilesize"] as? NSNumber)?.intValue == 26)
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
                                  ["defaults", "delete", "com.apple.dock", "autohide-delay"],
                                  ["defaults", "delete", "com.apple.dock", "tilesize"],
                                  ["defaults", "delete", "com.apple.dock", "magnification"],
                                  ["defaults", "delete", "com.apple.dock", "orientation"], restart])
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
        dock.folder.write(["{\"autohide\":false,\"autohideDelay\":0.25}"], to: "native-dock-backup.json")
        try! FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dock.folder.url.path)
        defer { try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dock.folder.url.path) }
        NativeDock.hide(dock.system)
        #expect(dock.commands.isEmpty)
    }

    @Test func onlyTheCurrentOwnerRestores() {
        let dock = FakeDock()
        dock.folder.write([], to: "empty")
        try! Data("123".utf8).write(to: dock.folder.url.appendingPathComponent("native-dock-owner"))
        #expect(NativeDock.isOwner("123", dock.system))
        #expect(!NativeDock.isOwner("122", dock.system))
    }

    @Test func backupNamesTheKeysItSaved() throws {
        let dock = FakeDock(["autohide": false, "autohide-delay": 0.25, "tilesize": 26,
                             "magnification": true, "orientation": "left"])
        NativeDock.hide(dock.system)
        let saved = try dock.saved()
        #expect(NSDictionary(dictionary: saved) == NSDictionary(dictionary: object("""
            {"autohide":false,"autohideDelay":0.25,"tilesize":26,"magnification":true,"orientation":"left",
             "savedKeys":["autohide","autohide-delay","tilesize","magnification","orientation"]}
            """)))
        let absent = FakeDock()
        NativeDock.hide(absent.system)
        #expect(try absent.saved().count == 1)
        #expect(try absent.saved()["savedKeys"] as? [String] == ["autohide", "autohide-delay", "tilesize", "magnification", "orientation"])
    }

    @Test func oldBackupRestoresOnlyWhatItSaved() {
        let dock = FakeDock(["tilesize": 26, "magnification": true, "orientation": "left"])
        dock.folder.write(["{\"autohide\":false,\"autohideDelay\":0.25}"], to: "native-dock-backup.json")
        NativeDock.restore(dock.system)
        #expect(dock.commands == [["defaults", "write", "com.apple.dock", "autohide", "-bool", "false"],
                                  ["defaults", "write", "com.apple.dock", "autohide-delay", "-float", "0.25"], restart])
        #expect(!NativeDock.isHidden(dock.system))
    }

    @Test func oldBackupIsCompletedWhenHiding() throws {
        let dock = FakeDock(["autohide": true, "autohide-delay": 1000, "tilesize": 26,
                             "magnification": true, "orientation": "left"])
        dock.folder.write(["{\"autohide\":false,\"autohideDelay\":0.25}"], to: "native-dock-backup.json")
        NativeDock.hide(dock.system)
        let saved = try dock.saved()
        #expect(saved["autohide"] as? Bool == false)
        #expect(saved["autohideDelay"] as? Double == 0.25)
        #expect(saved["tilesize"] as? Int == 26)
        #expect(saved["magnification"] as? Bool == true)
        #expect(saved["orientation"] as? String == "left")
        NativeDock.restore(dock.system)
        #expect((dock.values["tilesize"] as? NSNumber)?.intValue == 26)
        #expect(dock.values["autohide"] as? Bool == false)
        #expect((dock.values["autohide-delay"] as? NSNumber)?.floatValue == 0.25)
        #expect(dock.values["magnification"] as? Bool == true)
        #expect(dock.values["orientation"] as? String == "left")
    }

    @Test func failedRestoreKeepsTheBackup() {
        let dock = FakeDock(["tilesize": 26, "autohide-delay": 0.1])
        NativeDock.hide(dock.system)
        dock.failedKey = "tilesize"
        dock.values["orientation"] = nil
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(NativeDock.isHidden(dock.system))
        #expect(dock.restarts == 1)
        dock.failedKey = nil
        dock.commands = []
        NativeDock.restore(dock.system)
        #expect(!NativeDock.isHidden(dock.system))
        #expect((dock.values["tilesize"] as? NSNumber)?.intValue == 26)
        #expect(dock.restarts == 1)
    }

    @Test func unreadableBackupIsReplacedWhenHiding() throws {
        let dock = FakeDock(["tilesize": 26])
        dock.folder.write(["{"], to: "native-dock-backup.json")
        NativeDock.hide(dock.system)
        #expect(try dock.saved()["tilesize"] as? Int == 26)
        for damaged in [false, true] {
            let hidden = FakeDock(["tilesize": 6, "autohide-delay": 1000])
            if damaged { hidden.folder.write(["{"], to: "native-dock-backup.json") }
            NativeDock.hide(hidden.system)
            NativeDock.restore(hidden.system)
            #expect(hidden.values.isEmpty)
            #expect(!NativeDock.isHidden(hidden.system))
        }
    }

    @Test func appleDockFollowsTheEdge() throws {
        let dock = FakeDock(["orientation": "right"])
        NativeDock.hide(dock.system)
        let saved = try Data(contentsOf: dock.backupURL)
        for edge in [DockEdge.left, .right, .bottom] {
            dock.commands = []
            NativeDock.update(wanted: true, previous: true, edge: edge, system: dock.system)
            #expect(dock.values["orientation"] as? String == edge.rawValue)
            #expect(dock.restarts == 1)
            #expect(try Data(contentsOf: dock.backupURL) == saved)
        }
        dock.failedKey = "orientation"
        dock.commands = []
        NativeDock.update(wanted: true, previous: true, edge: .left, system: dock.system)
        #expect(dock.restarts == 0)
    }

    @Test func unchangedPositionDoesNotRestartTheDock() {
        let dock = FakeDock()
        NativeDock.hide(dock.system)
        dock.commands = []
        NativeDock.update(wanted: true, previous: true, edge: .bottom, system: dock.system)
        #expect(dock.commands.isEmpty)
        NativeDock.update(wanted: true, previous: true, edge: nil, system: dock.system)
        #expect(dock.values["orientation"] == nil)
        NativeDock.update(wanted: true, previous: true, edge: .bottom, system: dock.system)
        #expect(dock.restarts == 0)
        for contents in ["{", "{\"autohide\":false,\"autohideDelay\":0.25}"] {
            let damaged = FakeDock(["tilesize": 26])
            damaged.folder.write([contents], to: "native-dock-backup.json")
            NativeDock.update(wanted: true, previous: true, edge: .right, system: damaged.system)
            #expect(damaged.restarts == 1)
            #expect(damaged.values["orientation"] as? String == "right")
            NativeDock.restore(damaged.system)
            #expect((damaged.values["tilesize"] as? NSNumber)?.intValue == 26)
        }
    }

    @Test func withoutABarOnTheMainDisplayTheOriginalPositionStays() {
        for original: String? in [nil, "right"] {
            let dock = FakeDock(original.map { ["orientation": $0] } ?? [:])
            NativeDock.hide(dock.system, edge: nil)
            #expect(dock.values["orientation"] as? String == original)
            dock.commands = []
            NativeDock.update(wanted: true, previous: true, edge: .left, system: dock.system)
            #expect(dock.restarts == 1)
            dock.commands = []
            NativeDock.update(wanted: true, previous: true, edge: nil, system: dock.system)
            #expect(dock.values["orientation"] as? String == original)
            #expect(dock.restarts == 1)
            dock.commands = []
            NativeDock.update(wanted: true, previous: true, edge: nil, system: dock.system)
            #expect(dock.restarts == 0)
            NativeDock.update(wanted: true, previous: true, edge: .left, system: dock.system)
            #expect(dock.restarts == 1)
        }
    }

    @Test func mainDisplayDecidesTheEdge() {
        let defaults = TestDefaults()
        let settings = DockSettings(store: defaults.store, domain: defaults.name, nativeMinimizeToApp: false)
        settings.edge = .bottom
        settings.displays = ["a": DisplayPrefs(name: "A", edge: "left"), "b": DisplayPrefs(name: "B", edge: "right")]
        #expect(settings.mainDisplayEdge(screens: ["a", "b"], shown: ["a", "b"]) == .left)
        #expect(settings.mainDisplayEdge(screens: ["c", "b"], shown: ["c"]) == .bottom)
        #expect(settings.mainDisplayEdge(screens: ["a", "b"], shown: ["b"]) == nil)
        let dock = FakeDock()
        NativeDock.hide(dock.system, edge: settings.mainDisplayEdge(screens: ["a", "b"], shown: ["a", "b"]))
        dock.commands = []
        NativeDock.update(wanted: true, previous: true,
                          edge: settings.mainDisplayEdge(screens: ["b", "a"], shown: ["a", "b"]), system: dock.system)
        #expect(dock.values["orientation"] as? String == "right")
        #expect(dock.restarts == 1)
    }

    @Test func failedRestoreIsNotRepeatedOnEveryChange() {
        let dock = FakeDock(["tilesize": 26])
        NativeDock.update(wanted: true, previous: nil, edge: .bottom, system: dock.system)
        dock.failedKey = "tilesize"
        dock.commands = []
        NativeDock.update(wanted: false, previous: true, edge: .bottom, system: dock.system)
        #expect(dock.restarts == 1)
        #expect(NativeDock.isHidden(dock.system))
        dock.commands = []
        for _ in 0..<5 { NativeDock.update(wanted: false, previous: false, edge: .left, system: dock.system) }
        #expect(dock.commands.isEmpty)
        NativeDock.update(wanted: true, previous: false, edge: .left, system: dock.system)
        dock.failedKey = nil
        NativeDock.update(wanted: false, previous: true, edge: .left, system: dock.system)
        #expect(!NativeDock.isHidden(dock.system))
        #expect((dock.values["tilesize"] as? NSNumber)?.intValue == 26)
        NativeDock.update(wanted: true, previous: false, edge: .bottom, system: dock.system)
        dock.failedKey = "tilesize"
        NativeDock.update(wanted: false, previous: true, edge: .bottom, system: dock.system)
        dock.failedKey = nil
        NativeDock.restore(dock.system)
        #expect(!NativeDock.isHidden(dock.system))
        #expect((dock.values["tilesize"] as? NSNumber)?.intValue == 26)
    }

    @Test @MainActor func windowsStackAboveTheAppleDock() throws {
        _ = NSApplication.shared
        let base = Int(CGWindowLevelForKey(.dockWindow))
        #expect(DockWindowLevels.bar.rawValue == base + 1)
        let preview = WindowPreviewController()
        #expect(preview.panel.level.rawValue == base + 2)
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                            bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let rect = NSRect(x: 0, y: 0, width: 2, height: 2)
        let overlay = MinimizeOverlay(image: image, window: rect, effect: .scale, edge: .bottom, background: (image, rect))
        #expect(overlay.animationPanel.level.rawValue == base + 2)
        #expect(overlay.backgroundPanel?.level.rawValue == base - 1)
        #expect(try #require(overlay.backgroundPanel).level.rawValue < DockWindowLevels.bar.rawValue)
    }
}
