import AppKit
import SwiftUI
import UserNotifications

// Widget alerts (a finished timer, time to drink water): a card that comes out of the dock, next to
// the widget, and, if the user wants, also the macOS notification.

struct DockToastAction: Identifiable {
    let id = UUID()
    let title: String
    var primary = false
    let handler: () -> Void
}

/// Alert card above the dock. One at a time: a new alert replaces the previous one.
final class DockToast {
    static let shared = DockToast()

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private(set) var currentID: String?
    /// Where the alert is, if there is one.
    var frame: NSRect? { panel?.frame }
    private var currentKind: DockWidgetKind?

    /// Shows the alert near the `kind` widget (or mid-dock). With `duration` nil it stays until a click.
    func show(id: String, kind: DockWidgetKind?, symbol: String, tint: Color, title: String, message: String,
              actions: [DockToastAction], duration: TimeInterval? = nil) {
        close()
        currentID = id
        currentKind = kind
        let view = DockToastView(symbol: symbol, tint: tint, title: title, message: message, actions: actions) { [weak self] in
            self?.close()
        }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        // With sizingOptions empty, fittingSize comes back zero: measure the content separately.
        let measured = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 900, height: 400))
        let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        host.clipToTheme(radius: 18)
        panel.contentView = host
        panel.setFrame(NSRect(origin: origin(for: size, kind: kind), size: size), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }
        DispatchQueue.main.async { [weak panel] in panel?.invalidateShadow() }
        self.panel = panel
        if let duration {
            let work = DispatchWorkItem { [weak self] in
                if self?.currentID == id { self?.close() }
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    /// The font changes with the theme: measure again the alert already on screen.
    func themeChanged() {
        guard let panel, let host = panel.contentView as? NSHostingView<DockToastView> else { return }
        let measured = NSHostingController(rootView: host.rootView).sizeThatFits(in: CGSize(width: 900, height: 400))
        let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        host.clipToTheme(radius: 18)
        panel.setFrame(NSRect(origin: origin(for: size, kind: currentKind), size: size), display: true)
        DispatchQueue.main.async { [weak panel] in panel?.invalidateShadow() }
    }

    /// Closes the alert that came out of the `kind` widget.
    func close(kind: DockWidgetKind) {
        if currentKind == kind { close() }
    }

    /// Closes the alert `id` (or any, without `id`).
    func close(id: String? = nil) {
        if let id, id != currentID { return }
        hideWork?.cancel()
        hideWork = nil
        currentID = nil
        currentKind = nil
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }

    private func origin(for size: CGSize, kind: DockWidgetKind?) -> CGPoint {
        let gap: CGFloat = 12
        guard let delegate = AppDelegate.shared, let bar = delegate.dockBar() else {
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            return CGPoint(x: visible.midX - size.width / 2, y: visible.minY + gap)
        }
        // With the widget on another screen, the alert comes out next to its dock.
        let widget = kind.flatMap { delegate.widgetAnchor($0) }
        let rect = widget?.rect ?? bar.frame
        let barFrame = widget?.bar ?? bar.frame
        let screen = widget?.screen ?? bar.screen
        let edge = DockSettings.shared.edge(for: screen)
        let visible = screen.visibleFrame
        // Along the dock's axis, the notice stays within the bar's ends; then, within the screen.
        func placed(_ origin: CGPoint) -> CGPoint {
            var origin = origin
            if edge == .bottom {
                origin.x = keptWithinDock(origin.x, length: size.width, barMin: barFrame.minX, barMax: barFrame.maxX)
            } else {
                origin.y = keptWithinDock(origin.y, length: size.height, barMin: barFrame.minY, barMax: barFrame.maxY)
            }
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
            return origin
        }
        var origin: CGPoint
        // With a widget panel open, the alert comes out on its outer side, without covering it.
        if let open = WidgetPanelController.shared.frame {
            switch edge {
            case .bottom: origin = CGPoint(x: open.midX - size.width / 2, y: open.maxY + gap)
            case .left: origin = CGPoint(x: open.maxX + gap, y: open.midY - size.height / 2)
            case .right: origin = CGPoint(x: open.minX - gap - size.width, y: open.midY - size.height / 2)
            }
            return placed(origin)
        }
        switch edge {
        case .bottom: origin = CGPoint(x: rect.midX - size.width / 2, y: barFrame.maxY + gap)
        case .left: origin = CGPoint(x: barFrame.maxX + gap, y: rect.midY - size.height / 2)
        case .right: origin = CGPoint(x: barFrame.minX - gap - size.width, y: rect.midY - size.height / 2)
        }
        return placed(origin)
    }
}

struct DockToastView: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    let actions: [DockToastAction]
    let close: () -> Void
    @State private var shown = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(tint))
                .scaleEffect(shown ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize()
            Spacer(minLength: 4)
            ForEach(actions) { action in
                Button(action.title) {
                    action.handler()
                    close()
                }
                .buttonStyle(.borderless)
                .font(.callout.weight(action.primary ? .semibold : .regular))
                .foregroundStyle(action.primary ? tint : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(action.primary ? 0.1 : 0.06)))
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .dockThemed()
        .background(DockGlass(cornerRadius: 18))
        .fixedSize()
        .onAppear { withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { shown = true } }
    }
}

// MARK: macOS notification (optional)

/// System notifications, on only if the user asks in Settings (the dock alert always applies).
final class DockNotifier: NSObject, UNUserNotificationCenterDelegate, ObservableObject {
    static let shared = DockNotifier()

    static let waterCategory = "meudock.water"
    static let drankAction = "meudock.water.drank"
    static let snoozeAction = "meudock.water.snooze"

    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "alertsSystemNotifications")
            if enabled { requestAuthorization() }
        }
    }
    @Published private(set) var status: UNAuthorizationStatus = .notDetermined

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    private override init() {
        enabled = UserDefaults.standard.bool(forKey: "alertsSystemNotifications")
        super.init()
    }

    func setup() {
        center.delegate = self
        let drank = UNNotificationAction(identifier: Self.drankAction, title: String(localized: "I drank a glass"))
        let snooze = UNNotificationAction(identifier: Self.snoozeAction, title: String(localized: "In 15 min"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.waterCategory, actions: [drank, snooze], intentIdentifiers: []),
        ])
        refreshStatus()
    }

    func refreshStatus() {
        center.getNotificationSettings { settings in
            DispatchQueue.main.async { self.status = settings.authorizationStatus }
        }
    }

    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in self.refreshStatus() }
    }

    var statusText: String {
        switch status {
        case .authorized, .provisional: return String(localized: "Allowed (notifications)", defaultValue: "Allowed")
        case .denied: return String(localized: "Denied in System Settings")
        default: return String(localized: "Not asked yet (notifications)", defaultValue: "Not asked yet")
        }
    }

    func post(id: String, title: String, body: String, category: String? = nil) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func remove(id: String) {
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Removes the already delivered ones whose id starts with `prefix`.
    func remove(prefix: String) {
        let center = self.center
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The dock alert already played the sound.
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            switch action {
            case Self.drankAction: WaterStore.shared.drink()
            case Self.snoozeAction: WaterStore.shared.snooze(minutes: 15)
            default: break
            }
        }
        completionHandler()
    }
}

/// System sounds for the alerts.
enum AlertSound: String, CaseIterable, Identifiable {
    case glass = "Glass", ping = "Ping", hero = "Hero", submarine = "Submarine", funk = "Funk", purr = "Purr", none = ""

    var id: String { rawValue }
    var title: String { self == .none ? String(localized: "None") : rawValue }

    func play() {
        guard self != .none else { return }
        NSSound(named: NSSound.Name(rawValue))?.play()
    }
}
