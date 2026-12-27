import AppKit
import UniformTypeIdentifiers
import WebKit

// The web side of custom widgets: serves the folder's files through its own scheme, with the
// network closed by the Content-Security-Policy, and gives the page the data and the theme.

enum WidgetWeb {
    static let scheme = "meudock-widget"

    static func url(_ widget: CustomWidget, _ page: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = widget.id
        components.path = "/" + page
        return components.url!
    }

    /// What changes the page's drawing. Compared to know when to redraw.
    struct Look: Equatable {
        var iconSize: Double
        var vertical: Bool
        var dark: Bool
        var accent: String
        var theme: DockTheme
    }

    static func currentLook() -> Look {
        let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let theme = DockTheme.current
        let system = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        let rgb = theme.accentHex ?? UInt32(system.redComponent * 255) << 16 | UInt32(system.greenComponent * 255) << 8 | UInt32(system.blueComponent * 255)
        let hex = String(format: "#%06x", rgb)
        let settings = DockSettings.shared
        return Look(iconSize: Double(settings.iconSize), vertical: settings.edge.isVertical, dark: dark, accent: hex, theme: theme)
    }

    /// The Bento font, embedded in the page: WebKit doesn't see the fonts registered by the app.
    private static let spaceGrotesk: String = {
        guard let url = Bundle.main.url(forResource: "SpaceGrotesk-Variable", withExtension: "ttf", subdirectory: "Fonts"),
              let data = try? Data(contentsOf: url) else { return "" }
        return "@font-face { font-family: 'Space Grotesk'; font-weight: 300 700; "
            + "src: url(data:font/ttf;base64,\(data.base64EncodedString())) format('truetype'); }"
    }()

    private static func css(_ look: Look, place: String) -> String {
        let ink = look.dark ? "255,255,255" : "0,0,0"
        // In the dock the font follows the icon size; in the panel it stays at normal size.
        let scale = place == "dock" ? min(max(look.iconSize / 56, 0.75), 1.6) : 1
        let variables = [
            "--md-text": "rgba(\(ink),0.92)",
            "--md-text-secondary": "rgba(\(ink),0.56)",
            "--md-accent": look.accent,
            "--md-on-accent": "#ffffff",
            "--md-surface": "rgba(\(ink),0.05)",
            "--md-field": "rgba(\(ink),0.08)",
            "--md-track": "rgba(\(ink),0.14)",
            "--md-divider": "rgba(\(ink),0.12)",
            "--md-radius": "12px",
            "--md-success": look.dark ? "#32d74b" : "#248a3d",
            "--md-failure": look.dark ? "#ff453a" : "#d70015",
            "--md-running": look.dark ? "#ffd60a" : "#b25000",
            "--md-font": look.theme.cssFont,
            "--md-font-weight": "400",
            "--md-font-scale": String(format: "%.2f", scale),
        ]
        let block = variables.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value);" }.joined(separator: " ")
        return """
        \(look.theme == .bento ? spaceGrotesk : "")
        :root { \(block) color-scheme: \(look.dark ? "dark" : "light"); }
        :where(html, body) { margin: 0; background: transparent; }
        :where(body) { font-family: var(--md-font); font-weight: var(--md-font-weight); color: var(--md-text); -webkit-font-smoothing: antialiased; }
        """
    }

    /// The `window.meudock` object.
    private static func bridge(_ state: [String: Any]) -> String {
        let json = (try? JSONSerialization.data(withJSONObject: state)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return """
        (() => {
          let state = \(json);
          const listeners = [];
          const waiting = [];
          const call = (listener) => {
            try { return listener(state.data, api); } catch (error) { console.error(error); }
          };
          const api = {
            get data() { return state.data; },
            get theme() { return { id: state.theme }; },
            get place() { return state.place; },
            get orientation() { return state.orientation; },
            get size() { return state.size; },
            onData(listener) {
              if (typeof listener !== 'function') return () => {};
              listeners.push(listener);
              if (state.data !== null) call(listener);
              return () => { const i = listeners.indexOf(listener); if (i >= 0) listeners.splice(i, 1); };
            },
            wait(promise) { waiting.push(promise); return promise; },
          };
          Object.defineProperty(window, 'meudock', { value: Object.freeze(api) });
          window.alert = () => {};
          window.confirm = () => false;
          window.prompt = () => null;
          const dress = () => {
            const root = document.documentElement;
            if (!root) return;
            root.dataset.mdPlace = state.place;
            root.dataset.mdOrientation = state.orientation;
            root.dataset.mdTheme = state.theme;
            let style = document.getElementById('meudock-theme');
            if (!style) {
              style = document.createElement('style');
              style.id = 'meudock-theme';
              (document.head || root).prepend(style);
            }
            style.textContent = state.css;
          };
          dress();
          document.addEventListener('DOMContentLoaded', dress, { once: true });
          const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
          // Delivers the data and waits for the page to finish drawing (with a deadline), so the snapshot comes out complete.
          Object.defineProperty(window, '__meudockDeliver', { value: async (data) => {
            state.data = data;
            dress();
            const work = listeners.map(call);
            window.dispatchEvent(new CustomEvent('meudock:data', { detail: data }));
            await Promise.race([Promise.allSettled(work), sleep(2000)]);
            await Promise.race([Promise.allSettled(waiting.splice(0)), sleep(4000)]);
            const images = Array.from(document.images).filter((image) => !image.complete)
              .map((image) => new Promise((done) => { image.onload = image.onerror = done; }));
            await Promise.race([Promise.all([document.fonts.ready, ...images]), sleep(1500)]);
            await sleep(60);
            return Math.ceil(document.body ? document.body.getBoundingClientRect().height : 0);
          } });
        })();
        """
    }

    /// The Content-Security-Policy doesn't reach WebRTC, which would talk to any server (STUN) even
    /// with the page "offline". Turned off in WebKit, which also applies to iframes.
    private static func disablePeerConnection(_ preferences: WKPreferences) {
        let selector = NSSelectorFromString("_setPeerConnectionEnabled:")
        guard preferences.responds(to: selector) else { return NSLog("MeuDock: widget: could not turn off WebRTC.") }
        typealias Setter = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(preferences.method(for: selector), to: Setter.self)(preferences, selector, false)
    }

    static func makeWebView(_ widget: CustomWidget, place: String, look: Look, data: Any?, size: CGSize) -> WidgetWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        disablePeerConnection(configuration.preferences)
        configuration.setURLSchemeHandler(WidgetSchemeHandler(widget: widget), forURLScheme: scheme)
        let state: [String: Any] = [
            "data": data ?? NSNull(),
            "place": place,
            "orientation": look.vertical ? "vertical" : "horizontal",
            "size": widget.manifest?.size ?? 1,
            "theme": look.dark ? "dark" : "light",
            "css": css(look, place: place),
        ]
        // The first onData only comes after delivery; the data stays out of the initial state so
        // the page doesn't draw twice.
        var initial = state
        initial["data"] = NSNull()
        configuration.userContentController.addUserScript(
            WKUserScript(source: bridge(initial), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WidgetWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        view.appearance = NSAppearance(named: look.dark ? .darkAqua : .aqua)
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    /// Delivers the data to the page; returns the content height, or nil if the page failed.
    @MainActor
    static func deliver(_ data: Any?, to view: WKWebView, completion: @escaping (CGFloat?) -> Void) {
        view.callAsyncJavaScript("return await window.__meudockDeliver(payload)", arguments: ["payload": data ?? NSNull()],
                                 in: nil, in: .page) { result in
            switch result {
            case .success(let height): completion((height as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0)
            case .failure(let error):
                NSLog("MeuDock: widget: the page failed: \(error.localizedDescription)")
                completion(nil)
            }
        }
    }
}

/// A widget's page: navigates only within its own folder. A link opened by a real click
/// goes to the browser; the page on its own opens nothing.
final class WidgetWebView: WKWebView {
    private(set) var lastClick = Date.distantPast
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        lastClick = Date()
        super.mouseUp(with: event)
    }

    func openExternally(_ url: URL) -> Bool {
        guard ["http", "https", "mailto"].contains(url.scheme?.lowercased()), Date().timeIntervalSince(lastClick) < 1 else { return false }
        lastClick = .distantPast
        return NSWorkspace.shared.open(url)
    }
}

/// Serves the files of the widget's folder, and nothing outside it.
final class WidgetSchemeHandler: NSObject, WKURLSchemeHandler {
    private let widget: CustomWidget

    init(widget: CustomWidget) { self.widget = widget }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.host == widget.id else { return fail(task) }
        let root = widget.folder.resolvingSymlinksInPath().path
        let file = widget.folder.appendingPathComponent(String(url.path.dropFirst())).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(root + "/"), let data = try? Data(contentsOf: file) else { return fail(task) }

        let sources = (["'self'", WidgetWeb.scheme + ":"] + (widget.manifest?.network ?? [])).joined(separator: " ")
        let own = "'self' \(WidgetWeb.scheme):"
        let policy = [
            "default-src \(own)",
            "script-src \(own) 'unsafe-inline'",
            "style-src \(own) 'unsafe-inline'",
            "connect-src \(sources)",
            "img-src \(sources) data:",
            "font-src \(sources) data:",
            "frame-src 'none'", "child-src 'none'", "worker-src 'none'", "object-src 'none'",
            "form-action 'none'", "base-uri 'none'",
        ].joined(separator: "; ")
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": type.hasPrefix("text/") || type.hasSuffix("json") || type.hasSuffix("javascript") ? type + "; charset=utf-8" : type,
            "Content-Length": String(data.count),
            "Content-Security-Policy": policy,
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
        ])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func fail(_ task: WKURLSchemeTask) {
        task.didFailWithError(URLError(.fileDoesNotExist))
    }
}

/// Delegate shared by the face and the panel.
final class WidgetPageDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    var onLoad: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var onOpenedLink: (() -> Void)?

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if url.scheme == WidgetWeb.scheme { return decisionHandler(.allow) }
        if action.navigationType == .linkActivated { open(url, from: webView) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { open(url, from: webView) }
        return nil
    }

    /// No widget uses the camera or microphone; without this WebKit would ask on MeuDock's behalf.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    private func open(_ url: URL, from webView: WKWebView) {
        if (webView as? WidgetWebView)?.openExternally(url) == true { onOpenedLink?() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onLoad?()
        onLoad = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onFailure?(String(localized: "The widget's page didn't load."))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onFailure?(String(localized: "The widget's page didn't load."))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onFailure?(String(localized: "The widget's page stopped working."))
    }
}

/// Draws a web widget's face off screen and returns the snapshot. Only the image goes in the dock, so
/// the page doesn't swallow clicks or dragging.
@MainActor
final class WidgetFaceRenderer {
    private let window: NSWindow
    private let view: WidgetWebView
    private let delegate = WidgetPageDelegate()
    private var loaded = false
    private var pending: (data: Any?, completion: (NSImage?, String?) -> Void)?
    private var watchdog: DispatchWorkItem?
    let look: WidgetWeb.Look
    let fingerprint: String

    init(widget: CustomWidget, look: WidgetWeb.Look) {
        self.look = look
        fingerprint = widget.fingerprint
        let size = CGFloat(look.iconSize)
        let span = CGFloat(widget.manifest?.size ?? 1)
        let frame = look.vertical ? CGSize(width: size, height: size * span) : CGSize(width: size * span, height: size)
        view = WidgetWeb.makeWebView(widget, place: "dock", look: look, data: nil, size: frame)
        window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: frame),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isExcludedFromWindowsMenu = true
        window.contentView = view
        // An off-screen window counts as covered, and WebKit freezes the page; this turns the check off.
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if view.responds(to: selector) {
            typealias Setter = @convention(c) (NSObject, Selector, Bool) -> Void
            unsafeBitCast(view.method(for: selector), to: Setter.self)(view, selector, false)
        }
        window.orderBack(nil)
        view.navigationDelegate = delegate
        view.uiDelegate = delegate
        delegate.onLoad = { [weak self] in
            self?.loaded = true
            self?.flush()
        }
        delegate.onFailure = { [weak self] message in self?.finish(nil, message) }
        view.load(URLRequest(url: WidgetWeb.url(widget, widget.manifest?.entry ?? "index.html")))
    }

    func render(_ data: Any?, completion: @escaping (NSImage?, String?) -> Void) {
        pending = (data, completion)
        armWatchdog()
        flush()
    }

    private func armWatchdog() {
        watchdog?.cancel()
        // A page stuck in an endless loop never responds: the timeout returns control.
        let work = DispatchWorkItem { [weak self] in self?.finish(nil, String(localized: "The widget's page didn't respond.")) }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    private func flush() {
        guard loaded, let job = pending else { return }
        view.isHidden = false
        WidgetWeb.deliver(job.data, to: view) { [weak self] height in
            guard let self, self.pending != nil else { return }
            guard height != nil else { return self.finish(nil, String(localized: "The widget's page failed.")) }
            let configuration = WKSnapshotConfiguration()
            configuration.afterScreenUpdates = true
            self.view.takeSnapshot(with: configuration) { [weak self] image, error in
                self?.finish(image, image == nil ? String(localized: "Couldn't draw the widget.") : nil)
            }
        }
    }

    private func finish(_ image: NSImage?, _ error: String?) {
        watchdog?.cancel()
        // Between one snapshot and the next the page stays hidden: WebKit stops the animations and holds
        // the timers, instead of drawing nonstop off screen.
        view.isHidden = true
        let job = pending
        pending = nil
        job?.completion(image, error)
    }

    func close() {
        watchdog?.cancel()
        pending = nil
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        window.contentView = nil
        window.close()
    }
}
