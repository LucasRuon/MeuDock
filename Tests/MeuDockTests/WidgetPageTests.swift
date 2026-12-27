import Foundation
import Testing
import WebKit
@testable import MeuDock

/// The name that widget pages no longer see, assembled so the source does not spell it.
private let oldName = "magic" + "dock"

private struct Timeout: Error { let step: String }

/// Lets the main run loop serve WebKit until `done`, failing after the deadline.
@MainActor
private func wait(for step: String, seconds: TimeInterval = 20, until done: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() {
        guard Date() < deadline else { throw Timeout(step: step) }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor
@Suite struct WidgetPageTests {
    @Test("A widget page sees only the MeuDock object and event")
    func bridge() async throws {
        let folder = TestFolder()
        folder.write([
            "<!doctype html><html><head><script>",
            "window.heard = { current: [], old: [] };",
            "window.addEventListener('meudock:data', (event) => window.heard.current.push(event.detail));",
            "window.addEventListener('\(oldName):data', (event) => window.heard.old.push(event.detail));",
            "</script></head><body>Widget</body></html>",
        ], to: "index.html")
        let widget = CustomWidget(id: "bridge-test", folder: folder.url)
        let payload: [String: Any] = ["title": "Build", "count": 3]

        let view = WidgetWeb.makeWebView(widget, place: "panel", look: WidgetWeb.currentLook(), data: payload,
                                         size: CGSize(width: 340, height: 200))
        let delegate = WidgetPageDelegate()
        var loaded = false
        delegate.onLoad = { loaded = true }
        view.navigationDelegate = delegate
        view.load(URLRequest(url: WidgetWeb.url(widget, "index.html")))
        try await wait(for: "the page to load") { loaded }

        var delivered = false
        var height: CGFloat?
        WidgetWeb.deliver(payload, to: view) { height = $0; delivered = true }
        try await wait(for: "the data to be delivered") { delivered }
        #expect(height != nil)

        var result: Result<Any, Error>?
        view.callAsyncJavaScript("""
            return JSON.stringify({
              type: typeof window.meudock,
              data: window.meudock && window.meudock.data,
              heard: window.heard.current,
              oldType: typeof window[name],
              oldPresent: name in window,
              oldHeard: window.heard.old.length,
            });
            """, arguments: ["name": oldName], in: nil, in: .page) { result = $0 }
        try await wait(for: "the page to answer") { result != nil }
        let seen = object(try #require(try result?.get() as? String))

        #expect(seen["type"] as? String == "object")
        #expect(seen["data"] as? NSDictionary == payload as NSDictionary)
        #expect(seen["heard"] as? NSArray == [payload] as NSArray)
        #expect(seen["oldType"] as? String == "undefined")
        #expect(seen["oldPresent"] as? Bool == false)
        #expect(seen["oldHeard"] as? Int == 0)
    }
}
