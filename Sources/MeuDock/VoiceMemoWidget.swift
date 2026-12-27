import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

// Voice memo: records from the default microphone to an .m4a file in a folder, and lists that folder's
// memos
// to play, rename, show in Finder and send to the Trash.

/// An audio file in the memos folder.
struct VoiceMemoFile: Identifiable, Equatable {
    let url: URL
    let created: Date
    let duration: TimeInterval
    let bytes: Int

    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }

    var dateText: String {
        let cal = Calendar.current
        let time = created.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if cal.isDateInToday(created) { return String(localized: "Today, ") + time }
        if cal.isDateInYesterday(created) { return String(localized: "Yesterday, ") + time }
        return created.formatted(.dateTime.day().month(.abbreviated)) + ", " + time
    }
}

/// Recording quality (AAC, mono).
enum VoiceMemoQuality: String, CaseIterable, Identifiable {
    case normal, high
    var id: String { rawValue }

    var title: String {
        switch self {
        case .normal: return String(localized: "Normal (64 kbps, ~0.5 MB per minute)")
        case .high: return String(localized: "High (192 kbps, ~1.4 MB per minute)")
        }
    }

    var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: self == .normal ? 64_000 : 192_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
    }
}

final class VoiceMemoSettings: ObservableObject {
    static let shared = VoiceMemoSettings()
    private let defaults = UserDefaults.standard

    /// ~/Music/Memos de voz: outside the folders macOS protects (Desktop, Documents, Downloads),
    /// so recording doesn't ask for folder access, only for the microphone.
    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Memos de voz", isDirectory: true)
    }

    @Published var folderPath: String? { didSet { defaults.set(folderPath, forKey: "memoFolder") } }
    @Published var quality: VoiceMemoQuality { didSet { defaults.set(quality.rawValue, forKey: "memoQuality") } }

    var folder: URL { folderPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultFolder }

    private init() {
        folderPath = defaults.string(forKey: "memoFolder")
        quality = VoiceMemoQuality(rawValue: defaults.string(forKey: "memoQuality") ?? "") ?? .normal
    }
}

final class VoiceMemoStore: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    static let shared = VoiceMemoStore()

    enum Phase: Equatable { case idle, recording, paused }
    enum Access { case unknown, granted, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    /// Latest microphone levels, 0...1, the newest at the end.
    @Published private(set) var levels: [CGFloat] = Array(repeating: 0, count: VoiceMemoStore.levelCount)
    @Published private(set) var memos: [VoiceMemoFile] = []
    @Published private(set) var lastSaved: URL?
    @Published var failure: String?

    @Published private(set) var playingID: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var playProgress: Double = 0

    static let levelCount = 36

    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var meterTimer: Timer?
    private var player: AVAudioPlayer?
    private var playTimer: Timer?
    private var watcher: DispatchSourceFileSystemObject?
    private var watchedPath: String?
    private var reloadID = 0

    var settings: VoiceMemoSettings { .shared }
    var isRecording: Bool { phase != .idle }

    var elapsedText: String { Self.clock(elapsed) }

    static func clock(_ time: TimeInterval) -> String {
        let total = max(0, Int(time.rounded(.down)))
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// The system's default microphone (the one recording uses).
    var inputName: String? { AVCaptureDevice.default(for: .audio)?.localizedName }

    // MARK: Permission

    func refreshAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: access = .granted
        case .notDetermined: access = .unknown
        default: access = .denied
        }
    }

    func requestAccess(then action: (() -> Void)? = nil) {
        refreshAccess()
        guard access == .unknown else {
            if access == .granted { action?() }
            return
        }
        // App without a Dock icon: the system prompt only comes to the front with the app active.
        NSApp.activate(ignoringOtherApps: true)
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                self.refreshAccess()
                if granted { action?() }
            }
        }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
        WidgetPanelController.shared.close()
    }

    // MARK: Folder

    func start() {
        refreshAccess()
        reload()
    }

    /// Re-reads the folder (in the background) and starts tracking changes made outside (Finder).
    func reload() {
        let folder = settings.folder
        watch(folder)
        reloadID += 1
        let id = reloadID
        let skip = recordingURL?.path
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Self.scan(folder, skipping: skip)
            DispatchQueue.main.async {
                guard id == self.reloadID else { return }
                self.memos = found
            }
        }
    }

    private static let audioExtensions: Set<String> = ["m4a", "aac", "mp3", "wav", "aif", "aiff", "caf"]

    private static func scan(_ folder: URL, skipping: String?) -> [VoiceMemoFile] {
        let keys: [URLResourceKey] = [.creationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                      options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { url -> VoiceMemoFile? in
            guard audioExtensions.contains(url.pathExtension.lowercased()), url.path != skipping,
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            var duration: TimeInterval = 0
            if let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 {
                duration = Double(file.length) / file.fileFormat.sampleRate
            }
            return VoiceMemoFile(url: url, created: values.creationDate ?? .distantPast, duration: duration,
                                 bytes: values.fileSize ?? 0)
        }
        .sorted { $0.created > $1.created }
    }

    private func watch(_ folder: URL) {
        guard watchedPath != folder.path else { return }
        watcher?.cancel()
        watcher = nil
        watchedPath = nil
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            // The folder was deleted or moved: stop watching and try again on the next read.
            if source.data.contains(.delete) || source.data.contains(.rename) {
                self.watcher?.cancel(); self.watcher = nil; self.watchedPath = nil
            }
            self.reload()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
        watchedPath = folder.path
    }

    func chooseFolder() {
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.canCreateDirectories = true
        open.directoryURL = settings.folder
        open.prompt = String(localized: "Use this folder")
        open.message = String(localized: "Folder where voice memos are kept.")
        WidgetPanelController.shared.close()
        NSApp.activate(ignoringOtherApps: true)
        guard open.runModal() == .OK, let url = open.url else { return }
        settings.folderPath = url.path == Self.standardFolder.path ? nil : url.path
        reload()
    }

    private static var standardFolder: URL { VoiceMemoSettings.defaultFolder }

    func useDefaultFolder() {
        settings.folderPath = nil
        reload()
    }

    func showFolder() {
        let folder = settings.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
        WidgetPanelController.shared.close()
    }

    // MARK: Record

    /// Starts recording (asks for the microphone the first time); while recording, ends and saves.
    func toggleRecording() {
        if isRecording { stop() } else { record() }
    }

    func record() {
        guard !isRecording else { return }
        failure = nil
        refreshAccess()
        switch access {
        case .unknown: requestAccess { [weak self] in self?.record() }; return
        case .denied: failure = String(localized: "MeuDock doesn't have access to the microphone."); return
        case .granted: break
        }
        guard AVCaptureDevice.default(for: .audio) != nil else {
            failure = String(localized: "No microphone found.")
            return
        }
        stopPlayback()
        let folder = settings.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            failure = String(localized: "Couldn't create the folder \(folder.lastPathComponent).")
            return
        }
        let url = Self.newFileURL(in: folder)
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings.quality.settings)
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                failure = String(localized: "The microphone didn't start recording.")
                return
            }
            self.recorder = recorder
            recordingURL = url
        } catch {
            failure = String(localized: "Couldn't record: \(error.localizedDescription)")
            return
        }
        lastSaved = nil
        elapsed = 0
        levels = Array(repeating: 0, count: Self.levelCount)
        phase = .recording
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in self?.meter() }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    func pauseOrResume() {
        guard let recorder else { return }
        switch phase {
        case .recording:
            recorder.pause()
            phase = .paused
        case .paused:
            recorder.record()
            phase = .recording
        case .idle: break
        }
    }

    /// Ends the recording and keeps the file.
    func stop(announce: Bool = true) {
        guard let recorder, isRecording else { return }
        elapsed = recorder.currentTime
        recorder.stop()
        let url = recordingURL
        finish()
        // Less than half a second: an accidental click, doesn't become a memo.
        if elapsed < 0.5, let url {
            try? FileManager.default.removeItem(at: url)
            reload()
            return
        }
        lastSaved = url
        reload()
        if announce, !WidgetPanelController.shared.isVisible || WidgetPanelController.shared.kind != .voiceMemo, let url {
            DockToast.shared.show(id: "memo-saved", kind: .voiceMemo, symbol: "waveform", tint: .red,
                                  title: String(localized: "Memo saved"), message: url.deletingPathExtension().lastPathComponent + " · " + Self.clock(elapsed),
                                  actions: [DockToastAction(title: String(localized: "Show in Finder")) {
                                      NSWorkspace.shared.activateFileViewerSelecting([url])
                                  }], duration: 5)
        }
    }

    /// Stops without keeping.
    func discard() {
        guard let recorder, isRecording else { return }
        recorder.stop()
        recorder.deleteRecording()
        finish()
        reload()
    }

    private func finish() {
        meterTimer?.invalidate()
        meterTimer = nil
        recorder = nil
        recordingURL = nil
        phase = .idle
        levels = Array(repeating: 0, count: Self.levelCount)
    }

    private func meter() {
        guard let recorder else { return }
        elapsed = recorder.currentTime
        var level: CGFloat = 0
        if phase == .recording {
            recorder.updateMeters()
            // -50 dB or less is silence; 0 dB is the maximum.
            let power = CGFloat(recorder.averagePower(forChannel: 0))
            level = min(1, max(0, (power + 50) / 50))
        }
        levels.removeFirst()
        levels.append(level)
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        DispatchQueue.main.async {
            self.failure = String(localized: "Recording failed.")
            self.discard()
        }
    }

    /// "Memo 2026-12-22 22.10", and " 2", " 3" if it already exists.
    private static func newFileURL(in folder: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        let base = "Memo " + formatter.string(from: Date())
        var url = folder.appendingPathComponent(base + ".m4a")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).m4a")
            n += 1
        }
        return url
    }

    // MARK: Play

    func togglePlay(_ memo: VoiceMemoFile) {
        if playingID == memo.id, let player {
            if player.isPlaying { player.pause(); isPlaying = false } else { player.play(); isPlaying = true }
            return
        }
        guard !isRecording else { return }
        stopPlayback()
        do {
            let player = try AVAudioPlayer(contentsOf: memo.url)
            player.delegate = self
            guard player.play() else { failure = String(localized: "Couldn't play the memo."); return }
            self.player = player
            playingID = memo.id
            isPlaying = true
            playProgress = 0
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self, let player = self.player, player.duration > 0 else { return }
                self.playProgress = player.currentTime / player.duration
            }
            RunLoop.main.add(timer, forMode: .common)
            playTimer = timer
        } catch {
            failure = String(localized: "Couldn't play the memo.")
        }
    }

    func seek(_ memo: VoiceMemoFile, to fraction: Double) {
        if playingID != memo.id { togglePlay(memo) }
        guard playingID == memo.id, let player else { return }
        let clamped = min(max(fraction, 0), 1)
        player.currentTime = clamped * player.duration
        playProgress = clamped
    }

    var playbackTime: TimeInterval { player?.currentTime ?? 0 }

    func stopPlayback() {
        playTimer?.invalidate()
        playTimer = nil
        player?.stop()
        player = nil
        playingID = nil
        isPlaying = false
        playProgress = 0
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.stopPlayback() }
    }

    // MARK: File

    /// Renames it (without changing the extension). Returns false if it failed.
    @discardableResult
    func rename(_ memo: VoiceMemoFile, to newName: String) -> Bool {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != memo.name else { return true }
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else {
            failure = String(localized: "The name can't have / or : or start with a dot.")
            return false
        }
        let target = memo.url.deletingLastPathComponent().appendingPathComponent(name)
            .appendingPathExtension(memo.url.pathExtension)
        // Only the case changed ("meeting" → "Meeting"): on default APFS the destination "exists" and is the file
        // itself.
        let sameFile = name.lowercased() == memo.name.lowercased()
        guard sameFile || !FileManager.default.fileExists(atPath: target.path) else {
            failure = String(localized: "There's already a memo called \(name).")
            return false
        }
        if playingID == memo.id { stopPlayback() }
        do {
            try FileManager.default.moveItem(at: memo.url, to: target)
        } catch {
            failure = String(localized: "Couldn't rename.")
            return false
        }
        failure = nil
        if lastSaved == memo.url { lastSaved = target }
        reload()
        return true
    }

    func trash(_ memo: VoiceMemoFile) {
        if playingID == memo.id { stopPlayback() }
        NSWorkspace.shared.recycle([memo.url]) { _, error in
            DispatchQueue.main.async {
                if error != nil { self.failure = String(localized: "Couldn't move to the Trash.") }
                if self.lastSaved == memo.url { self.lastSaved = nil }
                self.reload()
            }
        }
    }

    func reveal(_ memo: VoiceMemoFile) {
        NSWorkspace.shared.activateFileViewerSelecting([memo.url])
        WidgetPanelController.shared.close()
    }

    func copy(_ memo: VoiceMemoFile) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([memo.url as NSURL])
    }

    /// Ends the recording when the app quits, so the file isn't left broken. No on-screen notice:
    /// it runs before restoring Apple's Dock, which must not depend on creating a window.
    func shutdown() {
        if isRecording { stop(announce: false) }
        stopPlayback()
    }
}

// MARK: Level bars

/// Vertical bars with the latest microphone levels.
struct VoiceLevelBars: View {
    let levels: [CGFloat]
    var color: Color = .red
    var spacing: CGFloat = 2

    var body: some View {
        GeometryReader { geo in
            let count = CGFloat(levels.count)
            let width = max(1, (geo.size.width - spacing * (count - 1)) / count)
            HStack(alignment: .center, spacing: spacing) {
                ForEach(levels.indices, id: \.self) { index in
                    Capsule()
                        .fill(color)
                        .frame(width: width, height: max(width, geo.size.height * levels[index]))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: Face

struct VoiceMemoFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = VoiceMemoStore.shared

    var body: some View {
        WidgetCard(size: size) {
            if vertical { small } else { wide }
        }
        .faceService { store.start() }
    }

    private var tint: Color { store.phase == .paused ? .orange : .red }

    /// Record (or stop and save) button and the state beside it.
    private var wide: some View {
        HStack(spacing: size * 0.14) {
            // Without microphone access the button isn't a button: the click opens the panel, which explains.
            if store.access == .denied { button } else { button.faceAction(.record) }
            VStack(alignment: .leading, spacing: 0) {
                Text(store.isRecording ? (store.phase == .paused ? String(localized: "Paused (recording)", defaultValue: "Paused") : String(localized: "Recording"))
                     : String(localized: "Voice memo"))
                    .faceFont(size * 0.19, weight: .semibold)
                FaceFit(store.isRecording ? store.elapsedText
                     : store.access == .denied ? String(localized: "No permission") : String(localized: "Click the button"),
                        store.isRecording ? store.elapsedText : "")
                    .faceFont(size * 0.16, weight: .medium, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if store.isRecording, !FaceText.isCompact(size) {
                VoiceLevelBars(levels: Array(store.levels.suffix(9)), color: tint, spacing: max(1, size * 0.03))
                    .frame(width: size * 0.6, height: size * 0.4)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, size * 0.12)
        .frame(width: size * DockWidgetKind.voiceMemo.span, height: size)
    }

    private var button: some View {
        Image(systemName: store.isRecording ? "stop.fill" : "mic.fill")
            .font(.system(size: size * 0.26, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size * 0.62, height: size * 0.62)
            .background(Circle().fill(Color.red))
    }

    private var small: some View {
        VStack(spacing: size * 0.05) {
            if store.isRecording {
                HStack(spacing: size * 0.05) {
                    Group {
                        // Core Animation: a SwiftUI `repeatForever` redraws the dock on every frame.
                        if store.phase == .recording { LoopingArt(art: .dot, tint: .red) } else { Circle().fill(Color.orange) }
                    }
                    .frame(width: size * 0.12, height: size * 0.12)
                    Text(store.elapsedText)
                        .faceFont(size * 0.17, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                }
                VoiceLevelBars(levels: Array(store.levels.suffix(9)), color: tint, spacing: max(1, size * 0.03))
                    .frame(width: size * 0.62, height: size * 0.3)
            } else {
                Image(systemName: "mic.fill")
                    .font(.system(size: size * 0.34))
                    .foregroundStyle(.red)
                Text("Memo")
                    .faceFont(size * 0.14, weight: .medium)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(width: size, height: size)
    }
}

// MARK: Panel

struct VoiceMemoPanel: View {
    @ObservedObject private var store = VoiceMemoStore.shared
    @ObservedObject private var settings = VoiceMemoSettings.shared
    @State private var renaming: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Voice memo").dockFont(.title3.weight(.semibold))
                Spacer()
                Menu {
                    Button("Show folder in Finder") { store.showFolder() }
                    Button("Choose another folder…") { store.chooseFolder() }
                    if settings.folderPath != nil {
                        Button("Back to Music › Memos de voz") { store.useDefaultFolder() }
                    }
                    Divider()
                    Picker("Quality", selection: $settings.quality) {
                        ForEach(VoiceMemoQuality.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 15))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if store.access == .denied {
                deniedPrompt
            } else {
                recorderCard
            }
            if let failure = store.failure {
                Text(failure).dockFont(.caption).foregroundStyle(.red)
            }
            Divider()
            list
            HStack(spacing: 4) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Button(settings.folder.lastPathComponent) { store.showFolder() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(settings.folder.path)
                Spacer()
                if !store.memos.isEmpty {
                    Text(store.memos.count == 1 ? "1 memo" : "\(store.memos.count) memos").foregroundStyle(.tertiary)
                }
            }
            .dockFont(.caption)
        }
        .frame(width: 340)
        .onAppear { store.start() }
    }

    private var recorderCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(store.isRecording ? store.elapsedText : "0:00")
                    .dockFont(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(store.isRecording ? Color.primary : Color.secondary)
                    .frame(width: 92, alignment: .leading)
                VoiceLevelBars(levels: store.levels, color: store.phase == .paused ? .orange : .red)
                    .frame(height: 34)
                    .opacity(store.isRecording ? 1 : 0.25)
            }
            HStack(spacing: 18) {
                if store.isRecording {
                    roundButton(symbol: "xmark", tint: .secondary, help: String(localized: "Discard")) { store.discard() }
                }
                Button {
                    store.toggleRecording()
                } label: {
                    ZStack {
                        Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 3)
                        if store.isRecording {
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.red).frame(width: 22, height: 22)
                        } else {
                            Circle().fill(Color.red).padding(7)
                        }
                    }
                    .frame(width: 52, height: 52)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(store.isRecording ? "Stop and save" : "Record")
                if store.isRecording {
                    roundButton(symbol: store.phase == .paused ? "record.circle" : "pause.fill",
                                tint: store.phase == .paused ? .red : .primary,
                                help: store.phase == .paused ? String(localized: "Resume") : String(localized: "Pause")) { store.pauseOrResume() }
                }
            }
            Text(statusLine)
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var statusLine: String {
        switch store.phase {
        case .recording: return String(localized: "Recording… you can close the panel.")
        case .paused: return String(localized: "Paused")
        case .idle:
            if let saved = store.lastSaved { return String(localized: "Saved: ") + saved.deletingPathExtension().lastPathComponent }
            if store.access == .unknown { return String(localized: "macOS will ask for microphone access.") }
            return store.inputName.map { String(localized: "Microphone: ") + $0 } ?? String(localized: "No microphone found")
        }
    }

    private func roundButton(symbol: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var deniedPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: "mic.slash").font(.system(size: 28)).foregroundStyle(.secondary)
            Text("MeuDock doesn't have access to the microphone.").dockFont(.headline)
            Text("Allow it in System Settings > Privacy & Security > Microphone.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open System Settings") { VoiceMemoStore.openPrivacySettings() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var list: some View {
        if store.memos.isEmpty {
            Text("No memos yet.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        } else {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.memos) { memo in
                        VoiceMemoRow(memo: memo, store: store, renaming: $renaming)
                    }
                }
            }
            .frame(height: min(CGFloat(store.memos.count) * 52, 280))
        }
    }
}

struct VoiceMemoRow: View {
    let memo: VoiceMemoFile
    @ObservedObject var store: VoiceMemoStore
    @Binding var renaming: String?
    @State private var draft = ""
    @State private var hover = false
    @FocusState private var focused: Bool

    private var current: Bool { store.playingID == memo.id }

    var body: some View {
        HStack(spacing: 10) {
            Button { store.togglePlay(memo) } label: {
                Image(systemName: current && store.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(store.isRecording ? Color.secondary : Color.dockAccent)
            }
            .buttonStyle(.plain)
            .disabled(store.isRecording)
            .help(current && store.isPlaying ? "Pause" : "Listen")
            VStack(alignment: .leading, spacing: 3) {
                if renaming == memo.id {
                    TextField("Name", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .dockFont(.callout)
                        .focused($focused)
                        .onSubmit(commit)
                        .onExitCommand { renaming = nil }
                        .onAppear { draft = memo.name; focused = true }
                } else {
                    Text(memo.name)
                        .dockFont(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .onTapGesture(count: 2) { renaming = memo.id }
                }
                if current {
                    progress
                } else {
                    Text("\(memo.dateText) · \(VoiceMemoStore.clock(memo.duration))")
                        .dockFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if renaming == memo.id {
                Button("OK", action: commit).controlSize(.small)
            } else if hover || current {
                Menu {
                    menuItems
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(hover || current ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .contextMenu { menuItems }
        .onDrag { NSItemProvider(contentsOf: memo.url) ?? NSItemProvider() }
    }

    @ViewBuilder private var menuItems: some View {
        Button("Rename") { renaming = memo.id }
        Button("Show in Finder") { store.reveal(memo) }
        Button("Copy") { store.copy(memo) }
        Divider()
        Button("Move to Trash") { store.trash(memo) }
    }

    private var progress: some View {
        HStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(Color.dockAccent).frame(width: geo.size.width * store.playProgress)
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    store.seek(memo, to: value.location.x / max(geo.size.width, 1))
                })
            }
            .frame(height: 12)
            Text("\(VoiceMemoStore.clock(store.playProgress * memo.duration)) / \(VoiceMemoStore.clock(memo.duration))")
                .dockFont(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func commit() {
        if store.rename(memo, to: draft) { renaming = nil }
    }
}

// MARK: Settings

struct VoiceMemoSettingsSection: View {
    @ObservedObject var settings = VoiceMemoSettings.shared

    var body: some View {
        Section("Voice memo") {
            LabeledContent("Folder") {
                HStack {
                    Text(settings.folder.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Choose…") { VoiceMemoStore.shared.chooseFolder() }
                }
            }
            Picker("Quality", selection: $settings.quality) {
                ForEach(VoiceMemoQuality.allCases) { Text($0.title).tag($0) }
            }
            Text("Records AAC (.m4a), mono, from the system's default microphone. Recording continues with the panel closed; the dock face shows the time.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Menu bar menu

/// "Record voice memo" / "Stop and save memo" in the menu bar menu; the title follows the state.
final class MemoMenuItem: NSMenuItem {
    private var observer: AnyCancellable?

    init() {
        super.init(title: String(localized: "Record voice memo"), action: #selector(fire), keyEquivalent: "")
        target = self
        observer = VoiceMemoStore.shared.$phase.receive(on: DispatchQueue.main).sink { [weak self] phase in
            self?.title = phase == .idle ? String(localized: "Record voice memo") : String(localized: "Stop and save memo")
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { VoiceMemoStore.shared.toggleRecording() }
}
