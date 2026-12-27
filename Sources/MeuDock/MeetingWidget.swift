import AppKit
import CoreAudio
import CoreMediaIO
import EventKit
import SwiftUI

// Next meeting and video call (F5.3): the next Calendar event with the call link
// (Meet, Zoom, Teams, Webex, FaceTime) and the button to join, an alert in the dock shortly before
// it starts, and the ongoing call detector (camera or microphone in use by a call app or a
// browser).

// MARK: Call services

enum VideoCallService: String, CaseIterable {
    case meet, zoom, teams, webex, facetime, slack, discord, other

    var title: String {
        switch self {
        case .meet: return "Google Meet"
        case .zoom: return "Zoom"
        case .teams: return "Teams"
        case .webex: return "Webex"
        case .facetime: return "FaceTime"
        case .slack: return "Slack"
        case .discord: return "Discord"
        case .other: return String(localized: "Call link")
        }
    }

    var tint: Color {
        switch self {
        case .meet: return Color(red: 0.0, green: 0.6, blue: 0.45)
        case .zoom: return Color(red: 0.16, green: 0.45, blue: 0.95)
        case .teams: return Color(red: 0.36, green: 0.36, blue: 0.82)
        case .webex: return Color(red: 0.0, green: 0.62, blue: 0.75)
        case .facetime: return .green
        case .slack: return Color(red: 0.55, green: 0.2, blue: 0.55)
        case .discord: return Color(red: 0.35, green: 0.4, blue: 0.95)
        case .other: return Color.dockAccent
        }
    }

    /// Classifies a link by its address; nil if it doesn't look like a call.
    static func classify(_ url: URL) -> VideoCallService? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        func on(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if scheme == "zoommtg" || scheme == "zoomus" { return .zoom }
        if scheme == "msteams" { return .teams }
        if scheme == "facetime" { return .facetime }
        guard scheme == "https" || scheme == "http" else { return nil }
        if host == "meet.google.com", path.count > 1 { return .meet }
        if on("zoom.us") || on("zoomgov.com"), path.hasPrefix("/j/") || path.hasPrefix("/my/") || path.hasPrefix("/w/") || path.hasPrefix("/s/") { return .zoom }
        if host == "teams.microsoft.com", path.contains("meetup-join") || path.hasPrefix("/meet/") { return .teams }
        if host == "teams.live.com", path.hasPrefix("/meet/") { return .teams }
        if on("webex.com"), path.contains("/meet/") || path.contains("j.php") || path.contains("/join/") { return .webex }
        if host == "facetime.apple.com", path.hasPrefix("/join") { return .facetime }
        if host == "app.slack.com", path.contains("/huddle/") { return .slack }
        if on("whereby.com") || host == "meet.jit.si" || on("chime.aws") || host == "discord.gg" { return .other }
        return nil
    }

    /// Looks for the call link in the event's URL, location and notes.
    static func find(url: URL?, location: String?, notes: String?) -> (VideoCallService, URL)? {
        if let url, let service = classify(url) { return (service, url) }
        for text in [location, notes].compactMap({ $0 }) where !text.isEmpty {
            for link in links(in: text) {
                if let service = classify(link) { return (service, link) }
            }
        }
        return nil
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func links(in text: String) -> [URL] {
        guard let detector else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap(\.url)
    }

    // Apps that make calls, by bundle id (the microphone in use says which one).
    static func app(bundleID: String) -> VideoCallService? {
        let id = bundleID.lowercased()
        if id.hasPrefix("us.zoom.") { return .zoom }
        if id.hasPrefix("com.microsoft.teams") { return .teams }
        if id.hasPrefix("com.cisco.webex") || id.hasPrefix("com.webex.") { return .webex }
        if id == "com.apple.facetime" || id.hasPrefix("com.apple.avconferenced") { return .facetime }
        if id == "com.tinyspeck.slackmacgap" { return .slack }
        if id.hasPrefix("com.hnc.discord") { return .discord }
        return nil
    }

    static let browserPrefixes = ["com.google.chrome", "com.apple.safari", "com.apple.webkit", "org.mozilla.firefox",
                                  "com.microsoft.edgemac", "company.thebrowser.browser", "com.brave.browser",
                                  "com.operasoftware.opera", "com.vivaldi.vivaldi", "app.zen-browser", "com.openai.atlas"]

    static func isBrowser(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return browserPrefixes.contains { id.hasPrefix($0) }
    }
}

// MARK: Calendar meetings

struct MeetingItem: Identifiable, Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var calendarColor: Color
    var calendar: String
    var service: VideoCallService?
    var link: URL?

    func isNow(_ now: Date = Date()) -> Bool { start <= now && now < end }
}

/// Ongoing call, seen through the camera and microphone.
struct ActiveCall: Equatable {
    var since: Date
    var camera: Bool
    var microphone: Bool
    /// App or service of the call, when it can be known.
    var service: VideoCallService?
    var appName: String?

    /// Without a known app, all that is known is what is on.
    var identified: Bool { appName != nil || service != nil }

    var label: String {
        if let appName { return appName }
        if let service { return service.title }
        return camera ? String(localized: "Camera on") : String(localized: "Microphone on")
    }

    var title: String { identified ? String(localized: "In a call · \(label)") : label }
}

@MainActor
final class MeetingStore: ObservableObject {
    static let shared = MeetingStore()

    @Published private(set) var access: EventHub.Access = .unknown
    /// Timed events of the next 36 h (those that already started and haven't ended come first).
    @Published private(set) var meetings: [MeetingItem] = []
    @Published private(set) var call: ActiveCall?
    @Published private(set) var now = Date()
    @Published var leadMinutes: Int {
        didSet { UserDefaults.standard.set(leadMinutes, forKey: "meetingLeadMinutes"); announced.removeAll() }
    }
    @Published var onlyWithLink: Bool {
        didSet { UserDefaults.standard.set(onlyWithLink, forKey: "meetingOnlyWithLink"); reload() }
    }
    @Published var detectCalls: Bool {
        didSet {
            UserDefaults.standard.set(detectCalls, forKey: "meetingDetectCalls")
            if !detectCalls { setCall(nil) }
        }
    }
    @Published var announceCalls: Bool {
        didSet { UserDefaults.standard.set(announceCalls, forKey: "meetingAnnounceCalls") }
    }

    static let leadChoices = [0, 1, 2, 5, 10]

    private var started = false
    private var timer: Timer?
    private var announced: Set<String> = []
    private var observers: [NSObjectProtocol] = []
    private var debugCall = false
    /// Consecutive readings with no camera or microphone before considering the call over (avoids flicker).
    private var quietTicks = 0

    private init() {
        let defaults = UserDefaults.standard
        let lead = defaults.object(forKey: "meetingLeadMinutes") as? Int ?? 1
        leadMinutes = Self.leadChoices.contains(lead) ? lead : 1
        onlyWithLink = defaults.bool(forKey: "meetingOnlyWithLink")
        detectCalls = defaults.object(forKey: "meetingDetectCalls") as? Bool ?? true
        announceCalls = defaults.object(forKey: "meetingAnnounceCalls") as? Bool ?? true
    }

    /// Starts with the widget in the dock: the pre-meeting alert and the detector need to run
    /// even without the panel open.
    func start() {
        access = EventHub.access(for: .event)
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .EKEventStoreChanged, object: EventHub.store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // The first alert waits for the timer: when the app opens, the dock isn't on screen yet.
        reload()
    }

    func stop() {
        guard started else { return }
        started = false
        timer?.invalidate()
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        setCall(nil)
        DockToast.shared.close(kind: .nextMeeting)
    }

    func requestAccess() {
        EventHub.request(.event) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.access = EventHub.access(for: .event)
                self.reload()
            }
        }
    }

    private var lastReload = Date.distantPast
    private var tickCount = 0

    private func tick() {
        now = Date()
        tickCount += 1
        // Ended events drop out and the list moves on; EventKit reports the changes, so rereading
        // every minute is enough.
        if now.timeIntervalSince(lastReload) >= 60 { reload() }
        checkAlerts()
        if detectCalls { sampleCall() }
    }

    func reload() {
        lastReload = Date()
        access = EventHub.access(for: .event)
        if EventHub.sample { meetings = Self.sampleMeetings().filter { !onlyWithLink || $0.link != nil }; return }
        guard access == .granted else { meetings = []; return }
        let start = Date().addingTimeInterval(-12 * 3600)
        let end = Date().addingTimeInterval(36 * 3600)
        let predicate = EventHub.store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let now = Date()
        meetings = EventHub.store.events(matching: predicate)
            .filter { event in
                guard !event.isAllDay, event.endDate > now, event.status != .canceled else { return false }
                // A declined invitation doesn't count.
                if let me = event.attendees?.first(where: \.isCurrentUser), me.participantStatus == .declined { return false }
                return true
            }
            .map { event in
                let found = VideoCallService.find(url: event.url, location: event.location, notes: event.notes)
                return MeetingItem(id: (event.calendarItemExternalIdentifier ?? event.eventIdentifier ?? UUID().uuidString) + "|\(event.startDate.timeIntervalSince1970)",
                                   title: event.title?.isEmpty == false ? event.title! : String(localized: "(untitled)"),
                                   start: event.startDate, end: event.endDate,
                                   calendarColor: Color(nsColor: event.calendar?.color ?? .systemBlue),
                                   calendar: event.calendar?.title ?? "",
                                   service: found?.0, link: found?.1)
            }
            .filter { !onlyWithLink || $0.link != nil }
            .sorted { $0.start < $1.start }
    }

    /// What the face shows: the ongoing meeting with a link, otherwise the next one.
    var featured: MeetingItem? {
        if let current = meetings.first(where: { $0.isNow(now) && $0.link != nil }) { return current }
        return meetings.first(where: { $0.start > now }) ?? meetings.first(where: { $0.isNow(now) })
    }

    func join(_ meeting: MeetingItem) {
        guard let link = meeting.link else { return }
        NSWorkspace.shared.open(link)
        WidgetPanelController.shared.close()
        DockToast.shared.close(id: "meeting-soon")
    }

    func openInCalendar(_ meeting: MeetingItem) {
        // Calendar opens on the day through the ical:// scheme; without it, just opens the app.
        let stamp = Int(meeting.start.timeIntervalSinceReferenceDate)
        if let url = URL(string: "ical://ekevent/?method=show&options=more&date=\(stamp)"),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
            WidgetPanelController.shared.close()
        } else {
            EventHub.openApp("com.apple.iCal")
        }
    }

    // MARK: Alert before it starts

    private func checkAlerts() {
        for meeting in meetings where meeting.link != nil && !announced.contains(meeting.id) {
            let until = meeting.start.timeIntervalSince(now)
            let lead = TimeInterval(leadMinutes * 60)
            // Within the alert window, and no more than 2 min after it starts (Mac waking up).
            guard until <= lead, until > -120 else { continue }
            announced.insert(meeting.id)
            announce(meeting)
        }
        if announced.count > 200 { announced.removeAll() }
    }

    func announce(_ meeting: MeetingItem) {
        let minutes = Int((meeting.start.timeIntervalSince(Date()) / 60).rounded(.up))
        let when = minutes <= 0 ? String(localized: "Started now") : minutes == 1 ? String(localized: "Starts in 1 min") : String(localized: "Starts in \(minutes) min")
        let service = meeting.service?.title ?? String(localized: "Call (meeting)", defaultValue: "Call")
        AlertSound.glass.play()
        DockToast.shared.show(id: "meeting-soon", kind: .nextMeeting, symbol: "video.fill",
                              tint: meeting.service?.tint ?? Color.dockAccent,
                              title: meeting.title, message: "\(when) · \(service)",
                              actions: [
                                DockToastAction(title: String(localized: "Later")) {},
                                DockToastAction(title: String(localized: "Join"), primary: true) { [weak self] in self?.join(meeting) },
                              ], duration: 60)
        DockNotifier.shared.post(id: "meeting-\(meeting.id)", title: meeting.title, body: "\(when) · \(service)")
    }

    // MARK: Call detector

    private func sampleCall() {
        if debugCall { return }
        let reading = CallSensors.read()
        let own = Bundle.main.bundleIdentifier ?? ""
        let micApps = reading.micBundleIDs.filter { $0 != own }
        let callApp = micApps.lazy.compactMap { id in VideoCallService.app(bundleID: id).map { (id, $0) } }.first
        let browser = micApps.first(where: VideoCallService.isBrowser)
        // The microphone alone (dictation, memo, Siri) isn't a call: it has to be from a call app
        // or a browser. The camera being on is enough.
        let microphone = callApp != nil || browser != nil || (reading.micBundleIDs.isEmpty && reading.micRunning && reading.camera)
        guard reading.camera || microphone else {
            quietTicks += 1
            if quietTicks >= 2 { setCall(nil) }
            return
        }
        quietTicks = 0
        var service = callApp?.1
        var appName: String?
        if let id = callApp?.0 ?? browser { appName = Self.appName(bundleID: id) }
        if service == nil, browser != nil {
            // In the browser, the ongoing meeting says which one it is (Meet, Teams on the web…).
            service = meetings.first(where: { $0.isNow(now) && $0.link != nil })?.service
            if let service, service != .other { appName = service.title }
        }
        if service == nil, appName == nil, reading.camera {
            // Camera without an identified microphone: the open call app, if there is one.
            for app in NSWorkspace.shared.runningApplications {
                if let id = app.bundleIdentifier, let match = VideoCallService.app(bundleID: id) {
                    service = match
                    appName = app.localizedName
                    break
                }
            }
        }
        let since = call?.since ?? Date()
        setCall(ActiveCall(since: since, camera: reading.camera, microphone: microphone,
                           service: service, appName: appName))
    }

    private static func appName(bundleID: String) -> String? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let name = app.localizedName {
            return name
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func setCall(_ next: ActiveCall?) {
        let began = call == nil && next != nil
        let ended = call != nil && next == nil
        if call != next { call = next }
        if began, let next, announceCalls {
            var parts: [String] = []
            if next.camera { parts.append(String(localized: "camera")) }
            if next.microphone { parts.append(String(localized: "microphone")) }
            let using = parts.isEmpty ? String(localized: "In use") : parts.joined(separator: String(localized: " and ")).capitalizedFirstLetter + String(localized: " in use")
            DockToast.shared.show(id: "call", kind: .nextMeeting, symbol: next.camera ? "video.fill" : "mic.fill",
                                  tint: .red, title: next.title, message: using,
                                  actions: [
                                    DockToastAction(title: String(localized: "Mute microphone")) { SoundStore.shared.start(); SoundStore.shared.setInputMuted(true) },
                                    DockToastAction(title: "OK", primary: true) {},
                                  ], duration: 6)
        }
        if ended { DockToast.shared.close(id: "call") }
    }

    // MARK: Test

    func debugStartCall() {
        debugCall = true
        setCall(ActiveCall(since: Date().addingTimeInterval(-754), camera: true, microphone: true, service: .meet, appName: "Google Meet"))
    }

    func debugEndCall() {
        debugCall = false
        setCall(nil)
    }

    func debugAnnounce() {
        if let meeting = meetings.first(where: { $0.link != nil && $0.start > Date() }) { announce(meeting) }
    }

    static func sampleMeetings(bundle: Bundle = .main) -> [MeetingItem] {
        let base = Calendar.current.date(bySetting: .second, value: 0, of: Date()) ?? Date()
        func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
        let work = String(localized: "Work", bundle: bundle)
        let account = String(localized: "example", bundle: bundle)
        return [
            MeetingItem(id: "s1", title: String(localized: "Team daily", bundle: bundle), start: at(4), end: at(19), calendarColor: .blue, calendar: work,
                        service: .meet, link: URL(string: "https://meet.google.com/abc-defg-hij")),
            MeetingItem(id: "s2", title: String(localized: "Plan review with Ana", bundle: bundle), start: at(75), end: at(105), calendarColor: .orange, calendar: work,
                        service: .zoom, link: URL(string: "https://\(account).zoom.us/j/123456789")),
            MeetingItem(id: "s3", title: String(localized: "Dentist", bundle: bundle), start: at(240), end: at(300), calendarColor: .green, calendar: String(localized: "Personal", bundle: bundle)),
            MeetingItem(id: "s4", title: String(localized: "1:1 with Bruno", bundle: bundle), start: at(60 * 20), end: at(60 * 20 + 30), calendarColor: .purple, calendar: work,
                        service: .teams, link: URL(string: "https://teams.microsoft.com/l/meetup-join/19%3ameeting/0?context=x")),
        ]
    }
}

// MARK: Camera and microphone

/// Direct reading from Core Audio and CoreMediaIO: turns nothing on and asks for no permission.
enum CallSensors {
    struct Reading {
        var camera = false
        /// Some sound input device in use by any process.
        var micRunning = false
        /// Who is using the microphone (macOS 14.2 or newer).
        var micBundleIDs: [String] = []
    }

    static func read() -> Reading {
        var reading = Reading()
        reading.camera = cameraInUse()
        if #available(macOS 14.2, *) {
            reading.micBundleIDs = processesUsingInput()
            reading.micRunning = !reading.micBundleIDs.isEmpty || inputInUse()
        } else {
            reading.micRunning = inputInUse()
        }
        return reading
    }

    static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == 0 else { return false }
        for device in devices {
            var running = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                                    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                                                    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            if CMIOObjectGetPropertyData(device, &running, 0, nil, valueSize, &valueSize, &value) == 0, value != 0 {
                return true
            }
        }
        return false
    }

    /// Some device with input running (without knowing who uses it).
    static func inputInUse() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return false }
        for device in devices {
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioObjectPropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { continue }
            var running = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &running, 0, nil, &valueSize, &value) == noErr, value != 0 { return true }
        }
        return false
    }

    @available(macOS 14.2, *)
    static func processesUsingInput() -> [String] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return [] }
        var result: [String] = []
        for process in processes {
            var input = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                   mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(process, &input, 0, nil, &runningSize, &running) == noErr, running != 0 else { continue }
            var bundle = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                    mScope: kAudioObjectPropertyScopeGlobal,
                                                    mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(process, &bundle, 0, nil, &nameSize, &name) == noErr,
               let value = name?.takeRetainedValue() as String?, !value.isEmpty {
                result.append(value)
            } else {
                result.append("")
            }
        }
        return result
    }
}

// MARK: Format

enum MeetingFormat {
    /// "in 12 min", "in 1 h 05", "now", "5 min ago".
    static func relative(_ meeting: MeetingItem, now: Date) -> String {
        if meeting.isNow(now) {
            let left = Int(meeting.end.timeIntervalSince(now) / 60)
            return left <= 0 ? String(localized: "ending") : String(localized: "now · \(duration(minutes: left)) left")
        }
        let minutes = Int((meeting.start.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 0 { return String(localized: "now") }
        if minutes < 60 { return String(localized: "in \(minutes) min") }
        if minutes < 12 * 60 || Calendar.current.isDate(meeting.start, inSameDayAs: now) {
            return String(localized: "in \(duration(minutes: minutes))")
        }
        return day(meeting.start, now: now) + " " + meeting.start.formatted(date: .omitted, time: .shortened)
    }

    static func duration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(String(format: "%02d", rest))"
    }

    static func day(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "today") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return String(localized: "tomorrow") }
        return date.formatted(.dateTime.weekday(.abbreviated).day())
    }

    static func range(_ meeting: MeetingItem) -> String {
        meeting.start.formatted(date: .omitted, time: .shortened) + "–" + meeting.end.formatted(date: .omitted, time: .shortened)
    }

    static func elapsed(since: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: Face

/// Next meeting in the dock; red during a call.
struct MeetingFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = MeetingStore.shared

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if let call = store.call {
                    callContent(call)
                } else if store.access != .granted {
                    placeholder(symbol: "calendar.badge.exclamationmark", text: String(localized: "Calendar"))
                } else if let meeting = store.featured {
                    meetingContent(meeting)
                } else {
                    placeholder(symbol: "video", text: String(localized: "No meetings"))
                }
            }
            .frame(width: vertical ? size : size * DockWidgetKind.nextMeeting.span, height: vertical ? size * 2 : size)
        }
        // No `store.start()`: in the gallery and previews it would turn on alerts without the widget in the dock.
    }

    /// On the side and with a small icon the margin is minimal: "Join" at 9 pt needs almost the full width.
    private var pad: CGFloat { size * (!FaceText.isCompact(size) ? 0.12 : vertical ? 0.04 : 0.08) }

    /// When the meeting is, in the width of an icon: "Now", "3 min"/"3m", "2h" or the day.
    private func shortWhen(_ meeting: MeetingItem) -> [String] {
        let minutes = Int((meeting.start.timeIntervalSince(store.now) / 60).rounded(.up))
        if minutes <= 0 { return [String(localized: "Now (short)", defaultValue: "Now"), ""] }
        if minutes < 60 { return [String(localized: "\(minutes) min"), "\(minutes)m"] }
        if Calendar.current.isDate(meeting.start, inSameDayAs: store.now) { return ["\(minutes / 60)h", ""] }
        return [meeting.start.formatted(Date.FormatStyle(locale: L10n.locale).weekday(.abbreviated)).replacingOccurrences(of: ".", with: ""), ""]
    }

    private func placeholder(symbol: String, text: String) -> some View {
        VStack(spacing: size * 0.05) {
            Image(systemName: symbol).font(.system(size: size * 0.3)).foregroundStyle(.secondary)
            // On the side and with a small icon the words would break in the middle: only the symbol stays.
            if !vertical || !FaceText.isCompact(size) {
                // On the side the width is that of an icon: either the text fits whole, or only the symbol stays
                // (cutting words would turn "No meetings" into "Meetings").
                if vertical {
                    FaceFit(text)
                        .faceFont(size * 0.13, weight: .medium).foregroundStyle(.secondary)
                } else {
                    Text(text).faceFont(size * 0.13, weight: .medium).foregroundStyle(.secondary)
                        .lineLimit(FaceText.isCompact(size) ? 1 : 2).multilineTextAlignment(.center)
                }
            }
        }
        .padding(pad)
    }

    private func meetingContent(_ meeting: MeetingItem) -> some View {
        let tint = meeting.service?.tint ?? meeting.calendarColor
        let soon = meeting.isNow(store.now) || meeting.start.timeIntervalSince(store.now) < 10 * 60
        let narrow = vertical && FaceText.isCompact(size)
        let when = MeetingFormat.relative(meeting, now: store.now)
        let short = shortWhen(meeting)
        return VStack(alignment: .leading, spacing: size * 0.03) {
            HStack(spacing: size * 0.05) {
                if !narrow {
                    Image(systemName: meeting.link != nil ? "video.fill" : "calendar")
                        .font(.system(size: size * 0.13, weight: .semibold))
                        .foregroundStyle(tint)
                }
                FaceFit(when, short[0], short[1])
                    .faceFont(size * 0.13, weight: .semibold)
                    .foregroundStyle(soon ? tint : .secondary)
            }
            Text(meeting.title)
                .faceFont(size * 0.16, weight: .semibold)
                // Horizontal, the second line only fits from 64 pt up.
                .lineLimit(vertical ? (FaceText.isCompact(size) ? 3 : 4) : size >= 64 ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if FaceText.isCompact(size) && !vertical {
                // Only the time and title fit.
            } else if let service = meeting.service {
                FaceFit(soon ? (vertical ? String(localized: "Join") : String(localized: "Join · \(service.title)")) : service.title)
                    .faceFont(size * 0.115, weight: .medium)
                    .foregroundStyle(soon ? Color.white : tint)
                    .padding(.horizontal, soon && !narrow ? size * 0.07 : 0)
                    .padding(.vertical, soon ? size * 0.025 : 0)
                    .background(Capsule().fill(soon ? tint : .clear))
            } else {
                FaceFit(MeetingFormat.range(meeting), meeting.start.formatted(date: .omitted, time: .shortened))
                    .faceFont(size * 0.115).foregroundStyle(.secondary)
            }
        }
        .padding(pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func callContent(_ call: ActiveCall) -> some View {
        VStack(alignment: .leading, spacing: size * 0.04) {
            HStack(spacing: size * 0.05) {
                Circle().fill(Color.red).frame(width: size * 0.09, height: size * 0.09)
                // With no room for the words, the red dot says the same thing.
                FaceFit(call.identified ? String(localized: "In a call") : String(localized: "In use"))
                    .faceFont(size * 0.13, weight: .semibold).foregroundStyle(.red)
            }
            if vertical && FaceText.isCompact(size) {
                // In the width of an icon the name goes in whole or stays out (no "Googl / e Meet").
                FaceFit(call.label).faceFont(size * 0.16, weight: .semibold)
            } else if vertical || !FaceText.isCompact(size) {
                Text(call.label)
                    .faceFont(size * 0.16, weight: .semibold)
                    .lineLimit(vertical ? 3 : 1)
            }
            Spacer(minLength: 0)
            let elapsed = Text(MeetingFormat.elapsed(since: call.since, now: store.now))
                .faceFont(size * 0.14, weight: .medium, design: .rounded)
                .monospacedDigit()
                .lineLimit(1)
            let devices = HStack(spacing: size * 0.06) {
                if call.camera { Image(systemName: "video.fill") }
                if call.microphone { Image(systemName: "mic.fill") }
            }
            Group {
                if vertical {
                    VStack(alignment: .leading, spacing: size * 0.04) { elapsed; devices }
                } else {
                    HStack(spacing: size * 0.06) { elapsed; Spacer(minLength: 0); devices }
                }
            }
            .font(.system(size: size * 0.12))
            .foregroundStyle(.secondary)
        }
        .padding(pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.red.opacity(0.12))
    }
}

// MARK: Panel

struct MeetingPanel: View {
    @ObservedObject private var store = MeetingStore.shared
    @ObservedObject private var sound = SoundStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "video.fill").foregroundStyle(Color.dockAccent)
                Text("Meetings").dockFont(.headline)
                Spacer()
                Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .dockFont(.caption).foregroundStyle(.secondary)
            }
            if let call = store.call { callCard(call) }
            if store.access != .granted {
                EventAccessPrompt(type: .event, access: store.access) { store.requestAccess() }
            } else if store.meetings.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text(store.onlyWithLink ? "No meeting with a link until tomorrow." : "Nothing on the calendar until tomorrow.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            } else {
                list
            }
            Divider()
            HStack {
                Button("Open Calendar") { EventHub.openApp("com.apple.iCal") }
                Spacer()
                Text(store.leadMinutes == 0 ? "Alert at start time" : "Alert \(store.leadMinutes) min before")
                    .dockFont(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 360)
        .onAppear { store.start(); SoundStore.shared.start() }
    }

    private var list: some View {
        let groups = Dictionary(grouping: store.meetings.prefix(8)) { Calendar.current.startOfDay(for: $0.start) }
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(groups.keys.sorted(), id: \.self) { day in
                VStack(alignment: .leading, spacing: 2) {
                    Text(MeetingFormat.day(day, now: store.now).capitalizedFirstLetter)
                        .dockFont(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(groups[day] ?? []) { meeting in
                        MeetingRow(meeting: meeting, now: store.now)
                    }
                }
            }
        }
    }

    private func callCard(_ call: ActiveCall) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.red.opacity(0.18)).frame(width: 36, height: 36)
                Image(systemName: call.camera ? "video.fill" : "mic.fill").foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(call.title).dockFont(.callout.weight(.semibold))
                HStack(spacing: 6) {
                    Text(MeetingFormat.elapsed(since: call.since, now: store.now)).monospacedDigit()
                    if call.camera { Label("camera", systemImage: "video") }
                    if call.microphone { Label("microphone", systemImage: "mic") }
                }
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }
            Spacer()
            if sound.input != nil {
                Button {
                    sound.setInputMuted(!sound.inputMuted)
                } label: {
                    Image(systemName: sound.inputMuted ? "mic.slash.fill" : "mic.fill")
                        .frame(width: 18)
                }
                .help(sound.inputMuted ? "Unmute microphone" : "Mute the microphone")
                .tint(sound.inputMuted ? .red : nil)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.08)))
    }
}

private struct MeetingRow: View {
    let meeting: MeetingItem
    let now: Date
    @ObservedObject private var store = MeetingStore.shared
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(meeting.calendarColor).frame(width: 4, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title).dockFont(.callout.weight(.medium)).lineLimit(1)
                HStack(spacing: 4) {
                    Text(MeetingFormat.range(meeting))
                    Text("·")
                    Text(MeetingFormat.relative(meeting, now: now))
                        .foregroundStyle(meeting.isNow(now) ? Color.red : .secondary)
                }
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let service = meeting.service {
                Button {
                    store.join(meeting)
                } label: {
                    Label("Join", systemImage: "video.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(service.tint)
                .controlSize(.small)
                .help("Join via \(service.title)")
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { store.openInCalendar(meeting) }
        .help("Double-click to open in Calendar")
    }
}

private extension String {
    var capitalizedFirstLetter: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: Settings

struct MeetingSettingsSection: View {
    @ObservedObject private var store = MeetingStore.shared

    var body: some View {
        Section("Meetings and calls") {
            Picker("Alert before the meeting", selection: $store.leadMinutes) {
                ForEach(MeetingStore.leadChoices, id: \.self) { minutes in
                    Text(minutes == 0 ? "At start time" : "\(minutes) min before").tag(minutes)
                }
            }
            Toggle("Show only events with a call link", isOn: $store.onlyWithLink)
            Toggle("Detect a call in progress (camera and microphone)", isOn: $store.detectCalls)
            Toggle("Alert on the dock when a call starts", isOn: $store.announceCalls)
                .disabled(!store.detectCalls)
            Text("The link comes from the event's URL, location or notes (Google Meet, Zoom, Teams, Webex, FaceTime). A call is detected by the camera being on or the microphone being used by a calling app or browser; nothing is recorded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
