import AppKit
import Combine
import SwiftUI

// MARK: Now playing

/// What is playing, ready to show.
struct NowPlaying: Equatable {
    var title: String
    var artist: String
    var album: String
    /// Duration in seconds (some players don't report it).
    var duration: Double?
    /// Position at `timestamp`, in seconds.
    var elapsed: Double
    var timestamp: Date
    var rate: Double
    var playing: Bool
    /// App that is playing (for players that play through a helper process, the originating app).
    var bundleID: String
    var supported: Set<Int>
    var shuffle: Int?
    var repeatMode: Int?

    /// Identifies the track (to change the lyrics and the cover).
    var trackKey: String { "\(bundleID)|\(artist)|\(title)|\(album)" }

    /// Estimated position now, without asking the player again.
    func position(at now: Date = Date()) -> Double {
        var value = elapsed
        if playing { value += now.timeIntervalSince(timestamp) * (rate > 0 ? rate : 1) }
        if let duration, duration > 0 { value = min(value, duration) }
        return max(value, 0)
    }

    func supports(_ command: MusicCommand) -> Bool { supported.isEmpty || supported.contains(command.rawValue) }
}

/// MediaRemote commands used by the widget (the numbers are the framework's).
enum MusicCommand: Int {
    case play = 0, pause = 1, togglePlayPause = 2, next = 4, previous = 5
    case shuffle = 6, repeatMode = 7, seek = 24
}

/// Runs mediaremote-adapter (BSD-3): `/usr/bin/perl` is entitled to use MediaRemote,
/// which on macOS 15.4+ is closed to regular apps; the script loads the framework and prints
/// "now playing" as JSON, one line per change.
final class NowPlayingAdapter {
    private var process: Process?
    private var buffer = Data()
    private var state: [String: Any] = [:]
    private var startedAt = Date.distantPast
    private var failures = 0
    private var stopped = true
    private let queue = DispatchQueue(label: "MeuDock.nowplaying")

    /// Receives the whole state on each change (empty = nothing playing). Called on the main thread.
    var onChange: (([String: Any]) -> Void)?
    /// The adapter does not run (perl or framework missing, or macOS closed off access).
    var onFailure: ((String) -> Void)?

    static var script: URL? { Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl") }
    static var framework: URL? { Bundle.main.privateFrameworksURL?.appendingPathComponent("MediaRemoteAdapter.framework") }
    static var isAvailable: Bool {
        guard let script, let framework else { return false }
        return FileManager.default.fileExists(atPath: script.path) && FileManager.default.fileExists(atPath: framework.path)
    }

    func start() {
        guard stopped else { return }
        stopped = false
        failures = 0
        launch()
    }

    func stop() {
        stopped = true
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func launch() {
        guard !stopped else { return }
        guard let script = Self.script, let framework = Self.framework, Self.isAvailable else {
            onFailure?(String(localized: "mediaremote-adapter isn't in the app."))
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [script.path, framework.path, "stream", "--micros", "--debounce=60"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        buffer = Data()
        state = [:]
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self.queue.async { self.consume(data) }
        }
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.terminated(proc) }
        }
        do {
            try process.run()
            startedAt = Date()
            self.process = process
        } catch {
            onFailure?(String(localized: "Couldn't open /usr/bin/perl."))
        }
    }

    private func terminated(_ proc: Process) {
        guard proc === process, !stopped else { return }
        process = nil
        // A quick exit repeated means the adapter is failing; after three, give up and report it.
        if Date().timeIntervalSince(startedAt) < 5 { failures += 1 } else { failures = 0 }
        if failures >= 3 {
            onFailure?(String(localized: "macOS didn't allow reading what's playing (code \(proc.terminationStatus))."))
            stopped = true
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(failures + 1)) { [weak self] in self?.launch() }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = object["payload"] as? [String: Any] else { continue }
            if object["diff"] as? Bool == true {
                for (key, value) in payload {
                    if value is NSNull { state.removeValue(forKey: key) } else { state[key] = value }
                }
            } else {
                state = payload
            }
            let snapshot = state
            DispatchQueue.main.async { [weak self] in self?.onChange?(snapshot) }
        }
    }

    /// Runs an adapter command and returns the output on the main thread.
    static func read(_ arguments: [String], completion: @escaping (Data) -> Void) {
        guard let script, let framework, isAvailable else { return }
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = [script.path, framework.path] + arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            DispatchQueue.main.async { completion(data) }
        }
    }

    /// Runs a one-off adapter command (`send 2`, `seek 1000000`…).
    static func run(_ arguments: [String]) {
        guard let script, let framework, isAvailable else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = [script.path, framework.path] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }
}

/// Which apps the music widgets show playback from.
enum MusicSources: String, CaseIterable, Identifiable {
    case all, players, music, spotify
    static let key = "musicSources"

    static var current: MusicSources { MusicSources(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .all }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return String(localized: "All apps")
        case .players: return String(localized: "Spotify and Music")
        case .music: return String(localized: "Music only")
        case .spotify: return String(localized: "Spotify only")
        }
    }

    func follows(_ bundleID: String) -> Bool {
        switch self {
        case .all: return true
        case .players: return bundleID == "com.apple.Music" || bundleID == "com.spotify.client"
        case .music: return bundleID == "com.apple.Music"
        case .spotify: return bundleID == "com.spotify.client"
        }
    }
}

/// The Mac's "now playing": track, cover, originating app and controls.
final class MusicStore: ObservableObject {
    static let shared = MusicStore()

    @Published private(set) var current: NowPlaying?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var failure: String?
    /// Direction of the last track change requested here (for the cover animation).
    @Published private(set) var direction: Edge = .trailing

    private let adapter = NowPlayingAdapter()
    private var artworkKey: String?
    private var checkTimer: Timer?
    private var currentPID: Int32?
    /// The last state received, even from an app the widgets don't follow.
    private var lastState: [String: Any] = [:]
    private var watching: AnyCancellable?
    private var running = false

    private init() {
        adapter.onChange = { [weak self] state in self?.apply(state) }
        adapter.onFailure = { [weak self] message in self?.failure = message }
    }

    /// Starts listening while the widget is in the dock.
    func start() {
        guard watching == nil else { return }
        watching = DockWidgetStore.shared.$shown
            .map { $0.contains(.music) }
            .removeDuplicates()
            .sink { [weak self] inDock in
                guard let self else { return }
                if inDock { self.resume() } else { self.pause() }
            }
    }

    private func resume() {
        guard !running else { return }
        running = true
        failure = nil
        adapter.start()
        // The stream does not always report when another process starts playing (seen with players without a
        // bundle): check now and then and restart the stream if the track is different.
        checkTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: true) { [weak self] _ in self?.verify() }
    }

    private func verify() {
        guard running, failure == nil else { return }
        NowPlayingAdapter.read(["get", "--no-artwork"]) { [weak self] output in
            guard let self, self.running else { return }
            let object = try? JSONSerialization.jsonObject(with: output, options: [.fragmentsAllowed]) as? [String: Any]
            let title = object?["title"] as? String
            let pid = (object?["processIdentifier"] as? NSNumber)?.int32Value
            // Against what the adapter said, not against what is shown: an app the widgets don't follow
            // must not restart the stream on every check.
            if title != self.lastState["title"] as? String || (pid != nil && pid != self.currentPID) {
                self.adapter.stop()
                self.adapter.start()
            }
        }
    }

    private func pause() {
        guard running else { return }
        running = false
        checkTimer?.invalidate()
        checkTimer = nil
        adapter.stop()
        lastState = [:]
        clear()
    }

    private func clear() {
        current = nil
        artwork = nil
        artworkKey = nil
        LyricsStore.shared.trackChanged(nil)
    }

    /// Settings changed which apps count: reread the last state with the new filter.
    func sourcesChanged() {
        objectWillChange.send()
        apply(lastState)
    }

    /// When MeuDock quits: perl must not be left running on its own.
    func shutdown() { adapter.stop() }

    func retry() {
        failure = nil
        adapter.stop()
        adapter.start()
    }

    private func apply(_ state: [String: Any]) {
        guard running else { return }
        lastState = state
        let pid = (state["processIdentifier"] as? NSNumber)?.int32Value
        currentPID = pid
        let bundle = state["bundleIdentifier"] as? String
            ?? pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
            ?? pid.map { "pid:\($0)" }
        let parent = state["parentApplicationBundleIdentifier"] as? String
        guard let title = state["title"] as? String, !title.isEmpty, let bundle,
              MusicSources.current.follows(parent ?? bundle) else {
            clear()
            return
        }
        if !(parent ?? bundle).hasPrefix("pid:") { UserDefaults.standard.set(parent ?? bundle, forKey: "musicLastSource") }
        let micros = { (key: String) -> Double? in (state[key] as? NSNumber).map { $0.doubleValue / 1_000_000 } }
        let stamp = micros("timestampEpochMicros").map { Date(timeIntervalSince1970: $0) } ?? Date()
        let commands = (state["supportedCommands"] as? [[String: Any]] ?? [])
            .filter { $0["enabled"] as? Bool ?? true }
            .compactMap { ($0["id"] as? NSNumber)?.intValue }
        let info = NowPlaying(
            title: title,
            artist: state["artist"] as? String ?? "",
            album: state["album"] as? String ?? "",
            duration: micros("durationMicros").flatMap { $0 > 0 ? $0 : nil },
            elapsed: micros("elapsedTimeMicros") ?? 0,
            timestamp: stamp,
            rate: (state["playbackRate"] as? NSNumber)?.doubleValue ?? 0,
            playing: state["playing"] as? Bool ?? false,
            bundleID: parent ?? bundle,
            supported: Set(commands),
            shuffle: (state["shuffleMode"] as? NSNumber)?.intValue,
            repeatMode: (state["repeatMode"] as? NSNumber)?.intValue
        )
        let trackChanged = info.trackKey != current?.trackKey
        if info != current { current = info }
        if trackChanged { LyricsStore.shared.trackChanged(info) }

        // The cover sometimes arrives after the track; replace it only when a new one comes.
        if let base64 = state["artworkData"] as? String {
            let key = info.trackKey + "|\(base64.count)"
            if key != artworkKey, let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
                artworkKey = key
                artwork = image
            }
        } else if trackChanged {
            artwork = nil
            artworkKey = nil
        }
        if trackChanged && artwork == nil { fetchArtworkLater(for: info.trackKey) }
    }

    /// Some players publish the cover later and the stream does not always resend it: ask once with `get`.
    private func fetchArtworkLater(for key: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.running, self.current?.trackKey == key, self.artwork == nil else { return }
            NowPlayingAdapter.read(["get"]) { output in
                guard let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
                      object["title"] as? String == self.current?.title,
                      let base64 = object["artworkData"] as? String,
                      let data = Data(base64Encoded: base64), let image = NSImage(data: data) else { return }
                guard self.current?.trackKey == key, self.artwork == nil else { return }
                self.artworkKey = key + "|\(base64.count)"
                self.artwork = image
            }
        }
    }

    // MARK: Controls

    func togglePlayPause() {
        guard var info = current else { return }
        // Changes on screen right away; the player's confirmation arrives shortly after.
        info.elapsed = info.position()
        info.timestamp = Date()
        info.playing.toggle()
        current = info
        NowPlayingAdapter.run(["send", "\(MusicCommand.togglePlayPause.rawValue)", "--force"])
    }

    func next() {
        direction = .trailing
        NowPlayingAdapter.run(["send", "\(MusicCommand.next.rawValue)", "--force"])
    }

    func previous() {
        direction = .leading
        NowPlayingAdapter.run(["send", "\(MusicCommand.previous.rawValue)", "--force"])
    }

    func seek(to seconds: Double) {
        guard var info = current else { return }
        info.elapsed = max(seconds, 0)
        info.timestamp = Date()
        current = info
        NowPlayingAdapter.run(["seek", "\(Int(max(seconds, 0) * 1_000_000))"])
    }

    func perform(_ command: MusicCommand) {
        switch command {
        case .next: next()
        case .previous: previous()
        case .shuffle: toggleShuffle()
        case .repeatMode: cycleRepeat()
        default: togglePlayPause()
        }
    }

    var shuffleOn: Bool { (current?.shuffle ?? 1) > 1 }

    func toggleShuffle() {
        guard var info = current else { return }
        let next = shuffleOn ? 1 : 3
        info.shuffle = next
        current = info
        NowPlayingAdapter.run(["shuffle", "\(next)"])
    }

    /// Off → repeat the list → repeat the track → off.
    func cycleRepeat() {
        guard var info = current else { return }
        let next: Int
        switch info.repeatMode ?? 1 {
        case 3: next = 2
        case 2: next = 1
        default: next = 3
        }
        info.repeatMode = next
        current = info
        NowPlayingAdapter.run(["repeat", "\(next)"])
    }

    // MARK: Originating app

    /// Process without a bundle (only the pid, "pid:123").
    private func process(_ id: String) -> NSRunningApplication? {
        guard id.hasPrefix("pid:"), let pid = Int32(id.dropFirst(4)) else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    func appName(_ bundleID: String) -> String {
        if bundleID.hasPrefix("pid:") {
            if let name = process(bundleID)?.localizedName { return name }
            // Process without an app (command-line tool): the executable name.
            var path = [CChar](repeating: 0, count: 4096)
            if let pid = Int32(bundleID.dropFirst(4)), proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
                return URL(fileURLWithPath: String(cString: path)).lastPathComponent
            }
            return String(localized: "Another app")
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    func appIcon(_ bundleID: String) -> NSImage? {
        if bundleID.hasPrefix("pid:") { return process(bundleID)?.icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func openApp(_ bundleID: String) {
        if let app = process(bundleID) { app.activate(); return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Installed and followed players, for the panel with nothing playing.
    var installedPlayers: [String] {
        ["com.apple.Music", "com.spotify.client", "com.apple.podcasts", "com.tidal.desktop", "com.deezer.deezer-desktop"]
            .filter { MusicSources.current.follows($0) && NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    /// The app the widgets offer to open with nothing playing: the
    /// last one that played, or the first installed.
    var preferredPlayer: String? {
        if let last = UserDefaults.standard.string(forKey: "musicLastSource"), MusicSources.current.follows(last),
           NSWorkspace.shared.urlForApplication(withBundleIdentifier: last) != nil { return last }
        return installedPlayers.first
    }

    /// "Open Music", for the second line of faces with nothing playing.
    var idleHint: String {
        guard let player = preferredPlayer else { return String(localized: "Play something") }
        return String(localized: "Open \(appName(player))")
    }
}

// MARK: Lyrics (LRCLIB)

struct LyricLine: Equatable, Codable {
    var time: Double
    var text: String
}

enum LyricsResult: Codable, Equatable {
    case synced([LyricLine])
    case plain(String)
    case instrumental
    case notFound
}

enum LyricsState: Equatable {
    case off, loading, failed
    case ready(LyricsResult)
}

/// Fetches and keeps the lyrics of the track that is playing.
final class LyricsStore: ObservableObject {
    static let shared = LyricsStore()

    @Published private(set) var state: LyricsState = .off
    private var key: String?
    private var task: Task<Void, Never>?
    private var memory: [String: LyricsResult] = [:]

    private static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("com.lucasruon.MeuDock/lyrics", isDirectory: true)
    }

    func trackChanged(_ info: NowPlaying?) {
        task?.cancel()
        guard let info else { key = nil; state = .off; return }
        let key = info.trackKey
        self.key = key
        if let cached = memory[key] ?? Self.readDisk(key) {
            memory[key] = cached
            state = .ready(cached)
            return
        }
        state = .loading
        let query = LRCLIB.Query(title: info.title, artist: info.artist, album: info.album, duration: info.duration)
        task = Task {
            // Some tracks change title and artist in steps; wait for it to settle.
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let result = await LRCLIB.lookup(query)
            guard !Task.isCancelled else { return }
            DispatchQueue.main.async { LyricsStore.shared.finish(key, result) }
        }
    }

    private func finish(_ key: String, _ result: LyricsResult?) {
        guard self.key == key else { return }
        if let result {
            memory[key] = result
            Self.writeDisk(key, result)
            state = .ready(result)
        } else {
            state = .failed
        }
    }

    func reload() {
        guard let key else { return }
        memory[key] = nil
        try? FileManager.default.removeItem(at: Self.file(key))
        let info = MusicStore.shared.current
        self.key = nil
        trackChanged(info)
    }

    /// Current line of the synced lyrics at the given position.
    static func index(in lines: [LyricLine], at position: Double) -> Int? {
        var low = 0, high = lines.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= position + 0.15 { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return found
    }

    private struct Stored: Codable { var result: LyricsResult; var saved: Date }

    private static func file(_ key: String) -> URL {
        var hash: UInt64 = 1469598103934665603
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return cacheFolder.appendingPathComponent(String(hash, radix: 16) + ".json")
    }

    private static func readDisk(_ key: String) -> LyricsResult? {
        guard let data = try? Data(contentsOf: file(key)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        // "Not found" holds for one day: the lyrics may be added to LRCLIB later.
        if stored.result == .notFound && Date().timeIntervalSince(stored.saved) > 86_400 { return nil }
        return stored.result
    }

    private static func writeDisk(_ key: String, _ result: LyricsResult) {
        try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(Stored(result: result, saved: Date())) else { return }
        try? data.write(to: file(key))
    }
}

/// LRCLIB client (lrclib.net, open API with no key).
enum LRCLIB {
    struct Query { var title: String; var artist: String; var album: String; var duration: Double? }

    private struct Record: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.httpAdditionalHeaders = ["User-Agent": "MeuDock (personal app)"]
        return URLSession(configuration: config)
    }()

    /// `nil` = network failure; `.notFound` = LRCLIB does not have the lyrics.
    static func lookup(_ query: Query) async -> LyricsResult? {
        let artist = primaryArtist(query.artist)
        // 1. Exact search (title, artist, album and duration).
        if let duration = query.duration, !query.album.isEmpty {
            switch await get(title: query.title, artist: query.artist, album: query.album, duration: duration) {
            case .some(.some(let record)): if let result = result(record) { return result }
            case .some(.none): break
            case .none: return nil
            }
        }
        // 2. Open search, with the title without "(Remastered…)", "- Live" etc. and only the first artist.
        var sawResponse = false
        for title in Array(Set([query.title, simplifiedTitle(query.title)])) {
            guard let records = await search(title: title, artist: artist) else { continue }
            sawResponse = true
            if let best = best(records, duration: query.duration), let result = result(best) { return result }
        }
        return sawResponse ? .notFound : nil
    }

    private static func result(_ record: Record) -> LyricsResult? {
        if let synced = record.syncedLyrics, case let lines = parse(synced), !lines.isEmpty { return .synced(lines) }
        if let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty { return .plain(plain) }
        if record.instrumental == true { return .instrumental }
        return nil
    }

    /// Prefers synced lyrics with a duration within 3 s of the track; then any lyrics close to the duration.
    private static func best(_ records: [Record], duration: Double?) -> Record? {
        func close(_ record: Record) -> Bool {
            guard let duration, let other = record.duration else { return true }
            return abs(duration - other) <= 3
        }
        let near = records.filter(close)
        return near.first { $0.syncedLyrics?.isEmpty == false }
            ?? near.first { $0.plainLyrics?.isEmpty == false }
            ?? near.first { $0.instrumental == true }
    }

    /// `nil` = failure; `.some(nil)` = does not exist.
    private static func get(title: String, artist: String, album: String, duration: Double) async -> Record?? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "album_name", value: album),
            URLQueryItem(name: "duration", value: String(Int(duration.rounded()))),
        ]
        guard let url = components.url, let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { return .some(nil) }
        guard http.statusCode == 200 else { return nil }
        return .some(try? JSONDecoder().decode(Record.self, from: data))
    }

    private static func search(title: String, artist: String) async -> [Record]? {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [URLQueryItem(name: "track_name", value: title)]
            + (artist.isEmpty ? [] : [URLQueryItem(name: "artist_name", value: artist)])
        guard let url = components.url, let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode([Record].self, from: data)
    }

    static func primaryArtist(_ artist: String) -> String {
        var name = artist
        for separator in [" feat. ", " feat ", " ft. ", " featuring ", ", ", " & ", " x ", " e ", ";"] {
            if let range = name.range(of: separator, options: .caseInsensitive) { name = String(name[..<range.lowerBound]) }
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    static func simplifiedTitle(_ title: String) -> String {
        var text = title
        // Strips parts in parentheses/brackets and what comes after " - " (Remastered, Live, Radio Edit…).
        text = text.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        if let range = text.range(of: " - ") { text = String(text[..<range.lowerBound]) }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? title : trimmed
    }

    /// Reads the LRC format: `[mm:ss.xx] text`, several tags per line and `[offset:±ms]`.
    static func parse(_ lrc: String) -> [LyricLine] {
        var offset = 0.0
        var lines: [LyricLine] = []
        let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
        for raw in lrc.components(separatedBy: .newlines) {
            if raw.lowercased().hasPrefix("[offset:") {
                let value = raw.dropFirst(8).prefix { $0 != "]" }
                offset = (Double(value.trimmingCharacters(in: .whitespaces)) ?? 0) / 1000
                continue
            }
            let ns = raw as NSString
            let matches = stamp.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            for match in matches {
                let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                lines.append(LyricLine(time: max(minutes * 60 + seconds - offset, 0), text: text))
            }
        }
        return lines.sorted { $0.time < $1.time }
    }
}

// MARK: Widget settings

enum LyricsPlacement: String, CaseIterable, Identifiable {
    case below, beside
    var id: String { rawValue }
    var title: String { self == .below ? String(localized: "Bottom") : String(localized: "Beside") }
}

// MARK: Face in the dock

struct MusicFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = MusicStore.shared
    @ObservedObject private var lyrics = LyricsStore.shared
    @AppStorage("musicLyricsOnTile") private var lyricsOnTile = true
    @AppStorage("musicShowsLyrics") private var showsLyrics = true
    @AppStorage("musicShowsPlayButton") private var showsPlayButton = true

    var body: some View {
        WidgetCard(size: size) {
            if vertical { column } else { row }
        }
        .onAppear { store.start() }
    }

    private var column: some View {
        VStack(spacing: size * 0.1) {
            MusicCover(size: size)
                .overlay {
                    if showsPlayButton, let info = store.current {
                        MusicButton(symbol: info.playing ? "pause.fill" : "play.fill", diameter: size * 0.4,
                                    action: .music(.togglePlayPause), onCover: true)
                    }
                }
            Text(store.current?.title ?? String(localized: "Music"))
                .faceFont(size * 0.14, weight: .semibold)
                .lineLimit(FaceText.isCompact(size) ? 1 : 2)
                .multilineTextAlignment(.center)
            ProgressLine(height: size * 0.04)
        }
        .padding(size * 0.1)
        .frame(width: size, height: size * 2)
    }

    private var row: some View {
        HStack(spacing: size * 0.1) {
            MusicCover(size: size)
            VStack(alignment: .leading, spacing: size * 0.03) {
                Text(store.current?.title ?? String(localized: "Nothing playing"))
                    .faceFont(size * 0.17, weight: .semibold)
                    .lineLimit(1)
                secondLine
                    .faceFont(size * 0.14, weight: .medium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ProgressLine(height: size * 0.04)
                    .padding(.top, size * 0.06)
            }
            Spacer(minLength: 0)
            if showsPlayButton, let info = store.current {
                MusicButton(symbol: info.playing ? "pause.fill" : "play.fill", diameter: size * 0.46,
                            action: .music(.togglePlayPause))
            }
        }
        .padding(.horizontal, size * 0.12)
        .frame(width: size * DockWidgetKind.music.span, height: size)
    }

    /// Artist, or the lyrics line being sung.
    @ViewBuilder private var secondLine: some View {
        if let info = store.current, lyricsOnTile, showsLyrics, info.playing, case .ready(.synced(let lines)) = lyrics.state {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let index = LyricsStore.index(in: lines, at: info.position(at: context.date))
                let text = index.map { lines[$0].text } ?? ""
                Text(text.isEmpty ? "♪" : text)
                    .id(index ?? -1)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    .animation(.easeOut(duration: 0.25), value: index)
            }
        } else {
            Text(store.current.map { $0.artist.isEmpty ? store.appName($0.bundleID) : $0.artist } ?? store.idleHint)
        }
    }
}

/// The cover on the face, with the playing app's icon in the
/// corner (or the state, with no button showing it).
struct MusicCover: View {
    let size: CGFloat
    var side: CGFloat = 0.72
    @ObservedObject private var store = MusicStore.shared
    @AppStorage("musicShowsSource") private var showsSource = true
    @AppStorage("musicShowsPlayButton") private var showsPlayButton = true

    var body: some View {
        ArtworkView(image: store.artwork, bundleID: store.current?.bundleID, corner: size * 0.14)
            .frame(width: size * side, height: size * side)
            .overlay(alignment: .bottomTrailing) { badge.offset(x: size * 0.05, y: size * 0.05) }
    }

    @ViewBuilder private var badge: some View {
        if let info = store.current {
            if showsSource, let icon = store.appIcon(info.bundleID) {
                Image(nsImage: icon).resizable().frame(width: size * 0.3, height: size * 0.3)
            } else if !showsPlayButton {
                Image(systemName: info.playing ? "play.fill" : "pause.fill")
                    .font(.system(size: size * 0.13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: size * 0.26, height: size * 0.26)
                    .background(Circle().fill(.black.opacity(0.55)))
            }
        }
    }
}

/// Round button drawn on a face; with no action it is dimmed and the click opens the panel.
struct MusicButton: View {
    let symbol: String
    let diameter: CGFloat
    let action: FaceAction?
    var lit = false
    /// On top of the cover it needs a dark background.
    var onCover = false

    var body: some View {
        let button = Image(systemName: symbol)
            .dockFont(.system(size: diameter * 0.42, weight: .bold))
            .foregroundStyle(onCover ? Color.white : lit ? Color.dockAccent : Color.primary)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(onCover ? Color.black.opacity(0.5) : Color.primary.opacity(0.1)))
            .opacity(action == nil ? 0.35 : 1)
        if let action { button.faceAction(action) } else { button }
    }
}

/// "Cover", "Lyrics only", "Player" and "Mini player".
struct MusicStyleFace: View {
    let style: WidgetStyle
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = MusicStore.shared
    @ObservedObject private var lyrics = LyricsStore.shared

    var body: some View {
        content.faceService { store.start() }
    }

    @ViewBuilder private var content: some View {
        switch style {
        case .lyricsOnly where !vertical: line
        case .player: if vertical { controls(skip: 0.24, play: 0.36) } else { player }
        case .miniPlayer: if vertical { coverButton } else { mini }
        default:
            ArtworkView(image: store.artwork, bundleID: store.current?.bundleID, corner: size * 0.18)
                .frame(width: size * 0.76, height: size * 0.76)
                .opacity(store.current == nil ? 0.55 : 1)
        }
    }

    /// Play or pause; with nothing playing, the button opens the player.
    private var playSymbol: String { store.current?.playing == true ? "pause.fill" : "play.fill" }
    private var playAction: FaceAction? {
        store.current != nil ? .music(.togglePlayPause) : store.preferredPlayer.map(FaceAction.openPlayer)
    }

    private func skip(_ command: MusicCommand) -> FaceAction? {
        store.current?.supports(command) == true ? .music(command) : nil
    }

    private func controls(skip diameter: CGFloat, play: CGFloat) -> some View {
        HStack(spacing: size * 0.03) {
            MusicButton(symbol: "backward.fill", diameter: size * diameter, action: skip(.previous))
            MusicButton(symbol: playSymbol, diameter: size * play, action: playAction)
            MusicButton(symbol: "forward.fill", diameter: size * diameter, action: skip(.next))
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: size * 0.04) {
            Text(store.current?.title ?? String(localized: "Nothing playing"))
                .faceFont(size * 0.17, weight: .semibold)
            Text(store.current.map { $0.artist.isEmpty ? store.appName($0.bundleID) : $0.artist } ?? store.idleHint)
                .faceFont(size * 0.14, weight: .medium)
                .foregroundStyle(.secondary)
        }
        // A long title ends in an ellipsis.
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var player: some View {
        HStack(spacing: size * 0.08) {
            MusicCover(size: size)
            titles
            controls(skip: 0.34, play: 0.48)
            // Shuffle and repeat only when the player says it supports them.
            if let info = store.current, info.supports(.shuffle) || info.supports(.repeatMode) {
                VStack(spacing: size * 0.04) {
                    if info.supports(.shuffle) {
                        MusicButton(symbol: "shuffle", diameter: size * 0.3, action: .music(.shuffle), lit: store.shuffleOn)
                    }
                    if info.supports(.repeatMode) {
                        MusicButton(symbol: info.repeatMode == 2 ? "repeat.1" : "repeat", diameter: size * 0.3,
                                    action: .music(.repeatMode), lit: (info.repeatMode ?? 1) > 1)
                    }
                }
            }
        }
        .padding(.horizontal, size * 0.06)
    }

    private var mini: some View {
        HStack(spacing: size * 0.08) {
            titles
            MusicButton(symbol: playSymbol, diameter: size * 0.5, action: playAction)
        }
        .padding(.horizontal, size * 0.1)
    }

    private var coverButton: some View {
        ArtworkView(image: store.artwork, bundleID: store.current?.bundleID, corner: size * 0.18)
            .frame(width: size * 0.76, height: size * 0.76)
            .overlay { MusicButton(symbol: playSymbol, diameter: size * 0.42, action: playAction, onCover: true) }
    }

    @ViewBuilder private var line: some View {
        if let info = store.current, case .ready(.synced(let lines)) = lyrics.state {
            // When paused, the line does not change: no clock running for nothing.
            if info.playing {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    sung(lines, at: info.position(at: context.date))
                }
            } else {
                sung(lines, at: info.position())
            }
        } else {
            two(store.current?.title ?? String(localized: "Nothing playing"), status)
        }
    }

    private var status: String {
        guard store.current != nil else { return String(localized: "Lyrics only") }
        switch lyrics.state {
        case .off, .loading: return String(localized: "Looking for lyrics…")
        case .ready(.instrumental): return String(localized: "Instrumental")
        default: return String(localized: "No synced lyrics")
        }
    }

    private func sung(_ lines: [LyricLine], at position: TimeInterval) -> some View {
        let index = LyricsStore.index(in: lines, at: position)
        let text = index.map { lines[$0].text } ?? ""
        let next = (index ?? -1) + 1
        return two(text.isEmpty ? "♪" : text, lines.indices.contains(next) ? lines[next].text : "")
    }

    private func two(_ first: String, _ second: String) -> some View {
        VStack(spacing: size * 0.04) {
            Text(first).faceFont(size * 0.21, weight: .bold)
            Text(second.isEmpty ? " " : second)
                .faceFont(size * 0.15, weight: .medium)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, size * 0.1)
    }
}

/// Track cover; with no cover, the playing app's icon or a note.
struct ArtworkView: View {
    let image: NSImage?
    let bundleID: String?
    let corner: CGFloat

    var body: some View {
        GeometryReader { geo in
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [Color.pink.opacity(0.75), Color.orange.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "music.note")
                            .font(.system(size: geo.size.width * 0.42, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        }
    }
}

/// Small progress bar that moves on its own while playing.
struct ProgressLine: View {
    let height: CGFloat
    @ObservedObject private var store = MusicStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            GeometryReader { geo in
                let fraction = store.current.flatMap { info in info.duration.map { info.position(at: context.date) / $0 } } ?? 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.15))
                    Capsule().fill(Color.primary.opacity(0.7)).frame(width: geo.size.width * min(max(fraction, 0), 1))
                }
            }
        }
        .frame(height: height)
        .opacity(store.current?.duration == nil ? 0 : 1)
    }
}

// MARK: Panel

struct MusicPanel: View {
    @ObservedObject private var store = MusicStore.shared
    @ObservedObject private var lyrics = LyricsStore.shared
    @AppStorage("musicShowsLyrics") private var showsLyrics = true
    @AppStorage("musicLyricsOnTile") private var lyricsOnTile = true
    @AppStorage("musicLyricsPosition") private var placement: LyricsPlacement = .below
    @AppStorage("musicShowsSource") private var showsSource = true

    var body: some View {
        Group {
            if let failure = store.failure {
                unavailable(failure)
            } else if let info = store.current {
                if showsLyrics && placement == .beside {
                    HStack(alignment: .top, spacing: 16) {
                        player(info)
                        LyricsPane(info: info).frame(width: 300, height: 330)
                    }
                } else {
                    VStack(spacing: 14) {
                        player(info)
                        if showsLyrics { LyricsPane(info: info).frame(width: 300, height: 170) }
                    }
                }
            } else {
                idle
            }
        }
        .onAppear { store.start() }
    }

    private func player(_ info: NowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if showsSource, let icon = store.appIcon(info.bundleID) {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                if showsSource {
                    Button(store.appName(info.bundleID)) { store.openApp(info.bundleID) }
                        .buttonStyle(.plain)
                        .dockFont(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .help("Open app")
                }
                Spacer()
                options
            }
            ArtworkView(image: store.artwork, bundleID: info.bundleID, corner: 14)
                .frame(width: 240, height: 240)
                .frame(maxWidth: .infinity)
                .id(info.trackKey)
                .transition(.asymmetric(
                    insertion: .move(edge: store.direction).combined(with: .opacity),
                    removal: .opacity
                ))
                .animation(.spring(duration: 0.35), value: info.trackKey)
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title).dockFont(.headline).lineLimit(1)
                Text([info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — "))
                    .dockFont(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 300, alignment: .leading)
            SeekBar(info: info)
            controls(info)
        }
        .frame(width: 300)
    }

    private func controls(_ info: NowPlaying) -> some View {
        HStack {
            if info.supports(.shuffle) {
                Button { store.toggleShuffle() } label: {
                    Image(systemName: "shuffle").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(store.shuffleOn ? Color.dockAccent : .secondary)
                }
                .help("Shuffle")
            }
            Spacer()
            Button { store.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 20)) }
                .disabled(!info.supports(.previous))
                .help("Previous")
            Button { store.togglePlayPause() } label: {
                Image(systemName: info.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 30))
                    .frame(width: 44)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 18)
            .help(info.playing ? "Pause" : "Play")
            Button { store.next() } label: { Image(systemName: "forward.fill").font(.system(size: 20)) }
                .disabled(!info.supports(.next))
                .help("Next")
            Spacer()
            if info.supports(.repeatMode) {
                Button { store.cycleRepeat() } label: {
                    Image(systemName: info.repeatMode == 2 ? "repeat.1" : "repeat").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle((info.repeatMode ?? 1) > 1 ? Color.dockAccent : .secondary)
                }
                .help("Repeat")
            }
        }
        .buttonStyle(.plain)
        .frame(width: 300)
    }

    private var options: some View {
        Menu {
            Toggle("Show lyrics", isOn: $showsLyrics)
            Picker("Lyrics", selection: $placement) {
                ForEach(LyricsPlacement.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!showsLyrics)
            Toggle("Lyrics on the dock widget", isOn: $lyricsOnTile)
                .disabled(!showsLyrics)
            Divider()
            Button("Search lyrics again") { lyrics.reload() }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 14))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Options")
    }

    private var idle: some View {
        VStack(spacing: 12) {
            ArtworkView(image: nil, bundleID: nil, corner: 14).frame(width: 96, height: 96)
            Text("Nothing playing").dockFont(.headline)
            Text(MusicSources.current == .all
                 ? String(localized: "Play something in any app (Music, Spotify, browser…) and it shows up here.")
                 : String(localized: "The music widgets only follow: \(MusicSources.current.title)."))
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            let players = store.installedPlayers
            if !players.isEmpty {
                HStack(spacing: 10) {
                    ForEach(players, id: \.self) { id in
                        Button { store.openApp(id) } label: {
                            VStack(spacing: 3) {
                                if let icon = store.appIcon(id) { Image(nsImage: icon).resizable().frame(width: 34, height: 34) }
                                Text(store.appName(id)).dockFont(.caption2).lineLimit(1)
                            }
                            .frame(width: 64)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(width: 300)
        .padding(.vertical, 6)
    }

    private func unavailable(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(.orange)
            Text("Couldn't read what's playing").dockFont(.headline)
            Text(message).dockFont(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Try again") { store.retry() }
        }
        .frame(width: 300)
        .padding(.vertical, 6)
    }
}

/// Position bar: moves on its own and can be dragged.
struct SeekBar: View {
    let info: NowPlaying
    @State private var dragging: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = info.duration ?? 0
            let position = dragging ?? info.position(at: context.date)
            VStack(spacing: 4) {
                GeometryReader { geo in
                    let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.15))
                        Capsule().fill(Color.primary.opacity(dragging == nil ? 0.65 : 0.9))
                            .frame(width: geo.size.width * fraction)
                    }
                    .frame(height: dragging == nil ? 5 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0, info.supports(.seek) else { return }
                            dragging = min(max(value.location.x / geo.size.width, 0), 1) * duration
                        }
                        .onEnded { _ in
                            if let target = dragging { MusicStore.shared.seek(to: target) }
                            dragging = nil
                        })
                    .animation(.easeOut(duration: 0.12), value: dragging == nil)
                }
                .frame(height: 12)
                HStack {
                    Text(Self.time(position))
                    Spacer()
                    Text(duration > 0 ? "-" + Self.time(max(duration - position, 0)) : "")
                }
                .dockFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .frame(width: 300)
    }

    static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Lyrics that scroll with the music, the current line highlighted; click a line to jump to it.
struct LyricsPane: View {
    let info: NowPlaying
    @ObservedObject private var lyrics = LyricsStore.shared

    var body: some View {
        Group {
            switch lyrics.state {
            case .off, .loading:
                message(String(localized: "Looking for lyrics…"), symbol: "text.magnifyingglass")
            case .failed:
                VStack(spacing: 8) {
                    message(String(localized: "Can't reach LRCLIB."), symbol: "wifi.exclamationmark")
                    Button("Try again") { lyrics.reload() }.controlSize(.small)
                }
            case .ready(.notFound):
                message(String(localized: "Lyrics not found on LRCLIB."), symbol: "text.page.slash")
            case .ready(.instrumental):
                message(String(localized: "Instrumental"), symbol: "pianokeys")
            case .ready(.plain(let text)):
                ScrollView {
                    Text(text)
                        .dockFont(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                }
                .overlay(alignment: .bottomTrailing) {
                    Text("not synced").dockFont(.caption2).foregroundStyle(.tertiary).padding(4)
                }
            case .ready(.synced(let lines)):
                synced(lines)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(.secondary)
            Text(text).dockFont(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func synced(_ lines: [LyricLine]) -> some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { context in
            let current = LyricsStore.index(in: lines, at: info.position(at: context.date))
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            let isCurrent = index == current
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .dockFont(.system(size: isCurrent ? 17 : 15, weight: .bold))
                                .foregroundStyle(isCurrent ? Color.primary : Color.primary.opacity(index < (current ?? -1) ? 0.3 : 0.45))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { MusicStore.shared.seek(to: line.time) }
                                .id(index)
                        }
                    }
                    .padding(.vertical, 60)
                }
                .onChange(of: current) { _, value in
                    guard let value else { return }
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(value, anchor: .center) }
                }
                .onAppear {
                    if let current { proxy.scrollTo(current, anchor: .center) }
                }
            }
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                .init(color: .black, location: 0.85), .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom))
        }
    }
}

// MARK: Menus

/// The music controls in right-click menus: of the widget and of the Music and Spotify apps in the dock.
enum MusicMenu {
    static let scriptable = ["com.apple.Music", "com.spotify.client"]

    /// Widget menu: the controls for what is playing, or open the player.
    static func addWidgetItems(to menu: NSMenu) {
        let store = MusicStore.shared
        if let info = store.current {
            addControls(to: menu, info: info)
        } else if let player = store.preferredPlayer {
            menu.addItem(ClosureMenuItem(String(localized: "Open \(store.appName(player))")) { store.openApp(player) })
        } else {
            return
        }
        menu.addItem(.separator())
    }

    /// Menu of a running Music or Spotify. If it is the one playing, use "now playing"; if not, talk
    /// directly to the app via AppleScript (macOS asks the first time).
    static func addPlayerItems(to menu: NSMenu, bundleID: String) {
        guard scriptable.contains(bundleID) else { return }
        if let info = MusicStore.shared.current, info.bundleID == bundleID {
            addControls(to: menu, info: info)
        } else {
            let shuffle = bundleID == "com.spotify.client" ? "set shuffling to not shuffling" : "set shuffle enabled to not shuffle enabled"
            for (title, symbol, command) in [(String(localized: "Play or pause"), "playpause", "playpause"),
                                             (String(localized: "Next"), "forward", "next track"),
                                             (String(localized: "Previous"), "backward", "previous track"),
                                             (String(localized: "Shuffle"), "shuffle", shuffle)] {
                menu.addItem(ClosureMenuItem(title, symbol: symbol) { tell(bundleID, command) })
            }
        }
        menu.addItem(.separator())
    }

    private static func addControls(to menu: NSMenu, info: NowPlaying) {
        let store = MusicStore.shared
        func add(_ title: String, _ symbol: String, _ command: MusicCommand, on: Bool = false) {
            guard info.supports(command) else { return }
            let item = ClosureMenuItem(title, symbol: symbol) { store.perform(command) }
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        add(info.playing ? String(localized: "Pause") : String(localized: "Play"), info.playing ? "pause" : "play", .togglePlayPause)
        add(String(localized: "Next"), "forward", .next)
        add(String(localized: "Previous"), "backward", .previous)
        add(String(localized: "Shuffle"), "shuffle", .shuffle, on: store.shuffleOn)
        add(String(localized: "Repeat"), "repeat", .repeatMode, on: (info.repeatMode ?? 1) > 1)
    }

    /// Through `osascript`, without freezing the dock while macOS asks. If refused or failed, beep.
    private static func tell(_ bundleID: String, _ command: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "tell application id \"\(bundleID)\" to \(command)"]
        process.terminationHandler = { finished in
            guard finished.terminationStatus != 0 else { return }
            NSLog("MeuDock: \(bundleID) did not accept \"\(command)\"")
            DispatchQueue.main.async { NSSound.beep() }
        }
        try? process.run()
    }
}

// MARK: Music panel in Settings

struct MusicSettingsSection: View {
    @AppStorage("musicShowsLyrics") private var showsLyrics = true
    @AppStorage("musicLyricsOnTile") private var lyricsOnTile = true
    @AppStorage("musicLyricsPosition") private var placement: LyricsPlacement = .below
    @AppStorage(MusicSources.key) private var sources: MusicSources = .all
    @AppStorage("musicShowsSource") private var showsSource = true
    @AppStorage("musicShowsPlayButton") private var showsPlayButton = true

    var body: some View {
        Section("Lyrics") {
            Toggle("Show lyrics", isOn: $showsLyrics)
            Picker("Position in the panel", selection: $placement) {
                ForEach(LyricsPlacement.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!showsLyrics)
            Toggle("Lyrics on the dock widget", isOn: $lyricsOnTile)
                .disabled(!showsLyrics)
        }
        Section("Player") {
            Picker("Listen to", selection: $sources) {
                ForEach(MusicSources.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: sources) { _, _ in MusicStore.shared.sourcesChanged() }
            Toggle("Show the app that's playing", isOn: $showsSource)
            Toggle("Play button on the widget", isOn: $showsPlayButton)
        }
        Section {
            Text("In the Dock, right-click Music or Spotify to play, pause, skip and shuffle. macOS asks the first time.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
