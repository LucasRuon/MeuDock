import Foundation
import Testing
@testable import MeuDock

/// A fresh install gets the F11.6 defaults; for those already using MeuDock nothing changes.
@Suite struct FactoryDefaultsTests {
    private func settings(_ test: TestDefaults) -> DockSettings {
        DockSettings(store: test.store, domain: test.name, nativeMinimizeToApp: false)
    }

    private func saved(_ test: TestDefaults) -> [String: Any] { test.store.persistentDomain(forName: test.name) ?? [:] }

    @Test func newInstall() {
        let test = TestDefaults()
        let fresh = settings(test)
        #expect(fresh.iconSize == 64)
        #expect(fresh.magnifiedSize == 72)
        #expect(fresh.previewDelay == 0.35)
        #expect(fresh.reverseOnRight)
        #expect(fresh.switcherStyle == .dock)
        #expect(fresh.switcherOpening == .rise)
        #expect(saved(test)["dockWidgets"] as? [String] == DockSettings.factoryWidgets)
        // The settings stay with no saved key, and the second launch doesn't treat them as an existing user's.
        #expect(saved(test)["iconSize"] == nil)
        test.store.set(["/Applications/One.app"], forKey: "pinnedApps")
        #expect(settings(test).iconSize == 64)
        #expect(DockWidget.list(DockSettings.factoryWidgets).map(\.rawValue) == DockSettings.factoryWidgets)
    }

    @Test(arguments: ["pinnedApps", "onboardingCompleted", "workspaceShortcutsAssigned"])
    func existingUsersDoNotChange(evidence: String) {
        let test = TestDefaults()
        test.store.set(true, forKey: evidence)
        test.store.set(1.0, forKey: "previewDelay")
        let old = settings(test)
        #expect(old.iconSize == 52)
        #expect(old.magnifiedSize == 84)
        #expect(old.previewDelay == 1)
        #expect(!old.reverseOnRight)
        #expect(old.switcherStyle == .grid)
        #expect(old.switcherOpening == .appear)
        #expect(saved(test)["iconSize"] as? Double == 52)
        #expect(saved(test)["dockWidgets"] == nil)
    }
}
