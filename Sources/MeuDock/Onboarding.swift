import AppKit
import AVFoundation
import Contacts
import CoreBluetooth
import EventKit
import SwiftUI
import UserNotifications

// Permissions (F9.5): the ones MeuDock may ask for and the state of each (the tour is in Tour.swift).
// Reading the state never opens a system prompt; only the row's button asks.

enum PermissionState: Equatable {
    case granted, denied, notAsked
    /// macOS doesn't allow checking without asking (folders), or the target app is closed (Mail).
    case unknown
}

enum AppPermission: String, CaseIterable, Identifiable {
    case accessibility, screenRecording, inputMonitoring
    case calendar, reminders, contacts, microphone, appAudio, bluetooth, notifications, finder, mail, files

    var id: String { rawValue }

    /// The ones for the dock itself; the others only matter for those who use the feature.
    static let core: [AppPermission] = [.accessibility, .screenRecording, .inputMonitoring]
    static let onDemand = allCases.filter { !core.contains($0) }

    var title: String {
        switch self {
        case .accessibility: return String(localized: "Accessibility")
        case .screenRecording: return String(localized: "Screen Recording")
        case .inputMonitoring: return String(localized: "Input Monitoring")
        case .calendar: return String(localized: "Calendar")
        case .reminders: return String(localized: "Reminders")
        case .contacts: return String(localized: "Contacts")
        case .microphone: return String(localized: "Microphone")
        case .appAudio: return String(localized: "System audio recording")
        case .bluetooth: return "Bluetooth"
        case .notifications: return String(localized: "Notifications")
        case .finder: return String(localized: "Finder automation")
        case .mail: return String(localized: "Mail automation")
        case .files: return String(localized: "Files and folders")
        }
    }

    var detail: String {
        switch self {
        case .accessibility: return String(localized: "List, focus, minimize and close windows; keep maximized ones above the dock; read badges; handle the volume and brightness keys.")
        case .screenRecording: return String(localized: "Window images in previews and in the minimize effect. Without it, the app icon shows.")
        case .inputMonitoring: return String(localized: "Window switcher and minimize effect on ⌘M (the yellow button works without it).")
        case .calendar: return String(localized: "Calendar and Next meeting widgets.")
        case .reminders: return String(localized: "Reminders widget.")
        case .contacts: return String(localized: "Contacts widget.")
        case .microphone: return String(localized: "Recording in the Voice memo widget.")
        case .appAudio: return String(localized: "Single-app volume in the sound panel. Audio isn't recorded.")
        case .bluetooth: return String(localized: "Turn Bluetooth on and off in the Shortcuts widget.")
        case .notifications: return String(localized: "Only if you also turn on alerts as macOS notifications.")
        case .finder: return String(localized: "Empty the Trash.")
        case .mail: return String(localized: "Unread email widget. The status only shows with Mail open.")
        case .files: return String(localized: "Downloads, Desktop, Documents and browser profiles. macOS asks on first use.")
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .inputMonitoring: return "keyboard"
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .contacts: return "person.crop.circle"
        case .microphone: return "mic"
        case .appAudio: return "speaker.wave.2"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .notifications: return "bell"
        case .finder: return "trash"
        case .mail: return "envelope"
        case .files: return "folder"
        }
    }

    private var settingsURL: String {
        let privacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_"
        switch self {
        case .accessibility: return privacy + "Accessibility"
        case .screenRecording: return privacy + "ScreenCapture"
        case .inputMonitoring: return privacy + "ListenEvent"
        case .calendar: return privacy + "Calendars"
        case .reminders: return privacy + "Reminders"
        case .contacts: return privacy + "Contacts"
        case .microphone: return privacy + "Microphone"
        case .appAudio: return privacy + "AudioCapture"
        case .bluetooth: return privacy + "Bluetooth"
        case .notifications: return "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        case .finder, .mail: return privacy + "Automation"
        case .files: return privacy + "FilesAndFolders"
        }
    }

    func openSettings() {
        if let url = URL(string: settingsURL) { NSWorkspace.shared.open(url) }
    }
}

/// State of each permission, reread while a screen shows it.
final class PermissionCenter: ObservableObject {
    static let shared = PermissionCenter()

    @Published private(set) var states: [AppPermission: PermissionState] = [:]
    private let automationQueue = DispatchQueue(label: "MeuDock.permissions")
    private var automationBusy = false
    private var bluetoothManager: CBCentralManager?

    func state(_ permission: AppPermission) -> PermissionState { states[permission] ?? .unknown }

    func refresh() {
        set(.accessibility, WindowRegistry.isTrusted ? .granted : .notAsked)
        set(.screenRecording, WindowCapture.hasPermission ? .granted : .notAsked)
        set(.inputMonitoring, WindowMinimizer.canReadKeys ? .granted : .notAsked)
        set(.calendar, Self.state(of: .event))
        set(.reminders, Self.state(of: .reminder))
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: set(.contacts, .notAsked)
        case .denied, .restricted: set(.contacts, .denied)
        default: set(.contacts, .granted)
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: set(.microphone, .granted)
        case .notDetermined: set(.microphone, .notAsked)
        default: set(.microphone, .denied)
        }
        switch AudioCapturePermission.state {
        case .granted: set(.appAudio, .granted)
        case .denied: set(.appAudio, .denied)
        case .undecided: set(.appAudio, .notAsked)
        }
        switch CBManager.authorization {
        case .allowedAlways: set(.bluetooth, .granted)
        case .notDetermined: set(.bluetooth, .notAsked)
        default: set(.bluetooth, .denied)
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async {
                self.set(.notifications, status == .notDetermined ? .notAsked : status == .denied ? .denied : .granted)
            }
        }
        refreshAutomation()
    }

    func request(_ permission: AppPermission) {
        // App without a Dock icon: the system prompt only shows up in front with the app active.
        NSApp.activate(ignoringOtherApps: true)
        switch permission {
        // These three can only be checked in System Settings: the request puts MeuDock on the list.
        case .accessibility: WindowRegistry.requestTrust(); permission.openSettings()
        case .screenRecording: WindowCapture.requestPermission(); permission.openSettings()
        case .inputMonitoring: WindowMinimizer.requestKeys(); permission.openSettings()
        case .calendar: CalendarStore.shared.requestAccess()
        case .reminders: RemindersStore.shared.requestAccess()
        case .contacts: ContactsStore.shared.requestAccess()
        case .microphone: VoiceMemoStore.shared.requestAccess()
        case .appAudio: AudioCapturePermission.request { self.refresh() }
        case .bluetooth: bluetoothManager = CBCentralManager()
        case .notifications: DockNotifier.shared.requestAuthorization()
        case .finder: askAutomation("com.apple.finder")
        case .mail: askAutomation(MailUnreadStore.bundleID)
        case .files: permission.openSettings()
        }
    }

    private func set(_ permission: AppPermission, _ state: PermissionState) {
        if states[permission] != state { states[permission] = state }
    }

    private static func state(of type: EKEntityType) -> PermissionState {
        switch EKEventStore.authorizationStatus(for: type) {
        case .notDetermined: return .notAsked
        case .fullAccess, .authorized: return .granted
        default: return .denied
        }
    }

    /// The Automation query talks to another process and may take a while: off the main thread.
    private func refreshAutomation() {
        guard !automationBusy else { return }
        automationBusy = true
        automationQueue.async {
            let finder = Self.automation("com.apple.finder", ask: false)
            let mail = Self.automation(MailUnreadStore.bundleID, ask: false)
            DispatchQueue.main.async {
                self.automationBusy = false
                self.set(.finder, finder)
                self.set(.mail, mail)
            }
        }
    }

    private func askAutomation(_ bundleID: String) {
        // macOS only asks with the target app open.
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { _ = Self.automation(bundleID, ask: true) }
            }
            return
        }
        // Waits for the person's answer: never on the query queue or the main one.
        DispatchQueue.global().async { _ = Self.automation(bundleID, ask: true) }
    }

    private static func automation(_ bundleID: String, ask: Bool) -> PermissionState {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .unknown }
        switch AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case -1744: return .notAsked // errAEEventWouldRequireUserConsent
        default: return .unknown // procNotFound: the app is closed
        }
    }
}

/// A permission with its state and the button that fixes it; used in the tour and in Settings.
struct PermissionRow: View {
    let permission: AppPermission
    @ObservedObject private var center = PermissionCenter.shared

    var body: some View {
        let state = center.state(permission)
        HStack(spacing: 10) {
            Image(systemName: permission.symbol)
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.title)
                Text(permission.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                badge(state)
                if state != .granted {
                    // With Mail closed there is no state: the request opens Mail and asks.
                    let asks = state == .notAsked || (state == .unknown && permission == .mail)
                    Button(asks ? "Allow…" : "Open Settings…") {
                        if asks { center.request(permission) } else { permission.openSettings() }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func badge(_ state: PermissionState) -> some View {
        let (text, symbol, color): (String, String, Color) = {
            switch state {
            case .granted: return (String(localized: "Allowed"), "checkmark.circle.fill", .green)
            case .denied: return (String(localized: "Denied"), "xmark.circle.fill", .red)
            case .notAsked:
                // The dock's ones are needed right away; the others only when the feature is used.
                return AppPermission.core.contains(permission)
                    ? (String(localized: "Missing"), "exclamationmark.circle.fill", .orange)
                    : (String(localized: "Not asked yet"), "circle.dashed", .secondary)
            case .unknown: return (String(localized: "Unknown"), "questionmark.circle", .secondary)
            }
        }()
        return Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(color)
            .fixedSize()
    }
}
