import Foundation
import Testing
@testable import MeuDock

private func app(_ name: String) -> URL { URL(fileURLWithPath: "/Applications/\(name).app") }
private func noImport() -> (apps: [URL], folders: [URL]) {
    Issue.record("should not import from Apple's Dock")
    return ([], [])
}

/// `DockStore`'s lists: what it loads, writes and changes when pinning, moving and removing.
@Suite struct DockStoreTests {
    @Test func firstRunImportsFromAppleDockWithFinderFirst() {
        let test = TestDefaults()
        let lists = DockLists.load(test.store) { ([app("One"), finderURL], [URL(fileURLWithPath: "/tmp/Folder")]) }
        #expect(lists.pinned == [finderURL, app("One")])
        #expect(lists.folders.map(\.path) == ["/tmp/Folder"])
    }

    @Test func savedListCountsEvenWhenEmpty() {
        let test = TestDefaults()
        test.store.set([String](), forKey: "pinnedApps")
        let lists = DockLists.load(test.store, importDock: noImport)
        #expect(lists.pinned == [finderURL])
        #expect(lists.folders.isEmpty)
    }

    @Test func saveAndReadBack() {
        let test = TestDefaults()
        var lists = DockLists(pinned: [finderURL, app("One"), app("Two")], folders: [app("Three")])
        lists.save(test.store)
        #expect(DockLists.load(test.store, importDock: noImport) == lists)
        lists.remove(app("One"))
        lists.save(test.store)
        #expect(test.store.stringArray(forKey: "pinnedApps") == [finderURL.path, "/Applications/Two.app"])
    }

    @Test func movingAcrossSidesDoesNotDuplicate() {
        var lists = DockLists(pinned: [finderURL, app("One")], folders: [app("Two")])
        lists.place(app("One"), side: .trash, at: 99)
        #expect(lists.pinned == [finderURL])
        #expect(lists.folders == [app("Two"), app("One")])
        lists.place(app("One"), side: .apps, at: -5)
        #expect(lists.pinned == [finderURL, app("One")])
        #expect(lists.folders == [app("Two")])
    }

    @Test func finderStaysFirst() {
        var lists = DockLists(pinned: [finderURL, app("One")], folders: [])
        lists.remove(finderURL)
        lists.place(finderURL, side: .trash, at: 0)
        lists.place(app("Two"), side: .apps, at: 0)
        #expect(lists.pinned == [finderURL, app("Two"), app("One")])
        lists.replace(apps: [app("One"), finderURL], folders: [])
        #expect(lists.pinned == [finderURL, app("One")])
    }

    @Test func typedAddress() {
        #expect(DockItems.address(from: " example.com/a ") == "https://example.com/a")
        #expect(DockItems.address(from: "mailto:a@example.com") == "mailto:a@example.com")
        #expect(DockItems.address(from: "javascript:alert(1)") == nil)
        #expect(DockItems.address(from: "file:///etc/hosts") == nil)
        #expect(DockItems.address(from: "two words") == nil)
        #expect(DockItems.name(forAddress: "https://www.example.com/a") == "example.com")
    }
}
