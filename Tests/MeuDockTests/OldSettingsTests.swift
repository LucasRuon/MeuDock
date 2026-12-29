import Foundation
import Testing
@testable import MeuDock

/// What previous versions saved stays readable.
@Suite struct OldSettingsTests {
    /// A workspace as the first version saved it, without the fields that came later.
    private let firstWorkspace = """
    [{"id":"a","name":"Default","symbol":"house","apps":["/Applications/One.app"],"folders":[],"widgets":["clock"],"showsOtherApps":false},
     {"id":"b","name":"Other","symbol":"book","apps":[],"folders":[],"widgets":[],"showsOtherApps":true}]
    """

    @Test func oldWorkspacesGetTheNumberedShortcuts() {
        let test = TestDefaults()
        test.store.set(Data(firstWorkspace.utf8), forKey: "workspaces")
        test.store.set("b", forKey: "activeWorkspace")
        let store = WorkspaceStore(defaults: test.store)
        #expect(store.list.map(\.name) == ["Default", "Other"])
        #expect(store.activeID == "b")
        #expect(store.list[0].apps == ["/Applications/One.app"])
        #expect(!store.list[0].showsOtherApps)
        #expect(store.list[0].hidesFinder == nil)
        #expect(store.list.compactMap(\.shortcut) == [.number(1), .number(2)])
        #expect(store.nextEnabled)
        // The migration is saved and doesn't repeat.
        #expect(WorkspaceStore(defaults: test.store).list == store.list)
    }

    @Test func shortcutsTurnedOffInTheOldSettingStayOff() {
        let test = TestDefaults()
        test.store.set(Data(firstWorkspace.utf8), forKey: "workspaces")
        test.store.set(false, forKey: "workspaceShortcuts")
        let store = WorkspaceStore(defaults: test.store)
        #expect(store.list.allSatisfy { $0.shortcut == nil })
        #expect(!store.nextEnabled)
    }

    @Test func unreadableWorkspacesBecomeTheDefault() {
        let test = TestDefaults()
        test.store.set(Data("{}".utf8), forKey: "workspaces")
        test.store.set("gone", forKey: "activeWorkspace")
        let store = WorkspaceStore(defaults: test.store)
        #expect(store.list.count == 1)
        #expect(store.activeID == store.list[0].id)
    }

    @Test func savedSettingsWinAndMissingOnesComeFromFactory() {
        let test = TestDefaults()
        test.store.set("left", forKey: "edge")
        test.store.set(64.0, forKey: "iconSize")
        test.store.set("theme that does not exist", forKey: "theme")
        test.store.set(Data(#"{"display":{"name":"External"}}"#.utf8), forKey: "displays")
        let settings = DockSettings(store: test.store, domain: test.name, nativeMinimizeToApp: true)
        #expect(settings.edge == .left)
        #expect(settings.iconSize == 64)
        #expect(settings.theme == .glass)
        #expect(settings.minimizeToApp)
        #expect(settings.showTrash)
        #expect(settings.displays == ["display": DisplayPrefs(name: "External")])
    }

    @Test func savedWidgets() {
        let widgets = DockWidget.list(["clock", "clock.dayRing", "timers.focus#2", "clock", "nothing", "clock.focus", "timers#1"])
        #expect(widgets.map(\.rawValue) == ["clock", "clock.dayRing", "timers.focus#2"])
    }

    @Test func onlyPickedProvidersAreRead() {
        #expect(AIUsageStore.enabledProviders(saved: nil).isEmpty)
        #expect(AIUsageStore.enabledProviders(saved: ["codex", "gone"]) == [.codex])
    }

    @Test func installsThatUseTheWidgetsKeepThemOn() {
        let test = TestDefaults()
        DockSettings.settlePrivacyDefaults(test.store, saved: ["dockWidgets": ["clipboard.quickCopies", "aiUsage"]])
        #expect(test.store.bool(forKey: "clipEnabled"))
        #expect(test.store.stringArray(forKey: "aiProviders") == AIProvider.allCases.map(\.rawValue))
    }

    @Test func otherInstallsStartOff() {
        let test = TestDefaults()
        DockSettings.settlePrivacyDefaults(test.store, saved: ["dockWidgets": ["clock"]])
        #expect(test.store.object(forKey: "clipEnabled") == nil)
        #expect(test.store.object(forKey: "aiProviders") == nil)
        #expect(test.store.integer(forKey: "privacyVersion") == 1)
    }
}
