import Charts
import SwiftUI

// AI history (F10.10.2): tokens and estimated cost of the last 30 days, summed from the logs that
// Claude Code (`~/.claude/projects`) and Codex (`~/.codex/sessions` and `archived_sessions`) write on
// this Mac. Nothing leaves it.
//
// There are gigabytes of logs, so reading is incremental: each file keeps how far it was read and one
// 32-byte record per response. The day and the price only come in when summing, so changing the time zone
// or the price table doesn't require rereading anything.

enum AIHistorySource: Int, Codable, CaseIterable {
    case claude, codex

    var provider: AIProvider { self == .claude ? .claude : .codex }
    var title: String { self == .claude ? "Claude Code" : "Codex" }
}

/// One response from a model.
struct AIHistoryRecord {
    /// Identity of the response: the same response appears on several lines and, in a resumed or
    /// forked session, in several files.
    var key: UInt64 = 0
    var time: UInt32 = 0
    var model: UInt16 = 0
    var flags: UInt16 = 0
    var input: UInt32 = 0
    var cacheRead: UInt32 = 0
    var write5m: UInt32 = 0
    var write1h: UInt32 = 0
    var output: UInt32 = 0

    static let fast: UInt16 = 1
    static let usRegion: UInt16 = 2

    var use: AITokenUse {
        AITokenUse(input: Int(input), cacheRead: Int(cacheRead), write5m: Int(write5m), write1h: Int(write1h), output: Int(output))
    }
}

struct AIHistoryAmount: Equatable {
    var tokens = 0
    var cost = 0.0

    static func + (a: AIHistoryAmount, b: AIHistoryAmount) -> AIHistoryAmount {
        AIHistoryAmount(tokens: a.tokens + b.tokens, cost: a.cost + b.cost)
    }
}

struct AIHistoryDay: Identifiable, Equatable {
    var date: Date
    var amounts: [AIHistorySource: AIHistoryAmount] = [:]

    var id: Date { date }
    var total: AIHistoryAmount { amounts.values.reduce(AIHistoryAmount(), +) }
}

struct AIHistoryModel: Identifiable, Equatable {
    var name: String
    var source: AIHistorySource
    var amount = AIHistoryAmount()
    var priced = true

    var id: String { "\(source.rawValue)/\(name)" }
}

struct AIHistorySnapshot: Equatable {
    /// Thirty days, from the oldest to today.
    var days: [AIHistoryDay] = []
    /// From the one that cost most to the one that cost least.
    var models: [AIHistoryModel] = []
    /// How much each session spent in those days, by its identifier.
    var sessions: [String: AIHistoryAmount] = [:]

    var total: AIHistoryAmount { days.reduce(AIHistoryAmount()) { $0 + $1.total } }
    var today: AIHistoryAmount { days.last?.total ?? AIHistoryAmount() }
    var unpriced: [AIHistoryModel] { models.filter { !$0.priced } }
}

// MARK: Reading

enum AIHistoryScanner {
    static let dayCount = 30

    struct CachedFile: Codable {
        var source: AIHistorySource
        var offset: UInt64 = 0
        var models: [String] = []
        var records = Data()
        /// Codex: the model and the tier hold until the next line that changes them.
        var model: String?
        var fast = false
    }

    struct Cache: Codable {
        /// Changes when what is read from the logs changes, to reread everything.
        static let current = 1
        var version = Cache.current
        var files: [String: CachedFile] = [:]
    }

    /// In the test folder, logs and cache stay inside it.
    private static var testHome: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MEUDOCK_DEBUG"] != nil, let path = environment["MEUDOCK_AI_HOME"] else { return nil }
        return URL(fileURLWithPath: path)
    }

    private static func roots(_ home: URL) -> [(AIHistorySource, URL)] {
        // A session archived in Codex changes folder, but what it spent still counts.
        return [(.claude, home.appendingPathComponent(".claude/projects")), (.codex, home.appendingPathComponent(".codex/sessions")),
                (.codex, home.appendingPathComponent(".codex/archived_sessions"))]
    }

    private static func cacheURL(_ testHome: URL?) -> URL {
        if let testHome { return testHome.appendingPathComponent("ai-history.plist") }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeuDock/ai-history.plist")
    }

    /// Reads what came in since last time and sums the last 30 days. `progress` goes from 0 to 1.
    static func scan(now: Date = Date(), home: URL? = nil, progress: @escaping (Double) -> Void) -> AIHistorySnapshot {
        let testHome = home ?? self.testHome
        let cacheURL = cacheURL(testHome)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: 1 - dayCount, to: today) ?? today
        let cutoff = UInt32(max(0, start.timeIntervalSince1970))

        var cache = (try? Data(contentsOf: cacheURL)).flatMap { try? PropertyListDecoder().decode(Cache.self, from: $0) } ?? Cache()
        if cache.version != Cache.current { cache = Cache() }

        var pending: [(path: String, size: UInt64, file: CachedFile)] = []
        var sessionOf: [String: String] = [:]
        var kept: [String: CachedFile] = [:]
        for (source, root) in roots(testHome ?? FileManager.default.homeDirectoryForCurrentUser) {
            for log in AILocalTokens.files(under: root, modifiedAfter: start) {
                let path = log.url.path
                sessionOf[path] = sessionID(String(path.dropFirst(root.path.count)), source)
                var file = cache.files[path] ?? CachedFile(source: source)
                // File smaller than what was already read: it was rewritten.
                if log.size < file.offset { file = CachedFile(source: source) }
                if log.size == file.offset { kept[path] = file } else { pending.append((path, log.size, file)) }
            }
        }
        var changed = !pending.isEmpty || kept.count != cache.files.count

        let totalBytes = max(1, pending.reduce(UInt64(0)) { $0 + ($1.size - $1.file.offset) })
        let lock = NSLock()
        var done: UInt64 = 0
        // Largest first, so the parallel reads finish together.
        pending.sort { $0.size - $0.file.offset > $1.size - $1.file.offset }
        DispatchQueue.concurrentPerform(iterations: pending.count) { index in
            let item = pending[index]
            let file = read(URL(fileURLWithPath: item.path), into: item.file, since: cutoff)
            lock.lock()
            kept[item.path] = file
            done += item.size - item.file.offset
            let fraction = Double(done) / Double(totalBytes)
            lock.unlock()
            progress(fraction)
        }

        // Sum: each response only once, with the largest output (the first lines carry the partial one).
        var unique: [UInt64: (AIHistoryRecord, AIHistorySource, String)] = [:]
        var sessions: [String: AIHistoryAmount] = [:]
        var counted: [String: Set<UInt64>] = [:]
        for (path, file) in kept {
            var records = decode(file.records)
            // What left the window leaves the cache.
            let before = records.count
            records.removeAll { $0.time < cutoff }
            if records.count != before {
                kept[path]?.records = encode(records)
                changed = true
            }
            for record in records where Int(record.model) < file.models.count {
                // A session sums its files (the main one and those of the subagents), each response once.
                if let session = sessionOf[path], counted[session, default: []].insert(record.key).inserted {
                    let cost = AIPrices.cost(model: file.models[Int(record.model)], use: record.use,
                                             fast: record.flags & AIHistoryRecord.fast != 0,
                                             usRegion: record.flags & AIHistoryRecord.usRegion != 0)
                    sessions[session, default: AIHistoryAmount()] = sessions[session, default: AIHistoryAmount()]
                        + AIHistoryAmount(tokens: record.use.total, cost: cost ?? 0)
                }
                if let old = unique[record.key]?.0 {
                    var best = record.output > old.output ? record : old
                    best.time = min(old.time, record.time)
                    unique[record.key] = (best, file.source, record.output > old.output ? file.models[Int(record.model)] : unique[record.key]!.2)
                } else {
                    unique[record.key] = (record, file.source, file.models[Int(record.model)])
                }
            }
        }

        var days: [AIHistoryDay] = (0..<dayCount).compactMap {
            calendar.date(byAdding: .day, value: $0, to: start).map { AIHistoryDay(date: $0) }
        }
        var index: [Date: Int] = [:]
        for (i, day) in days.enumerated() { index[day.date] = i }
        var models: [String: AIHistoryModel] = [:]
        for (record, source, name) in unique.values {
            guard let i = index[calendar.startOfDay(for: Date(timeIntervalSince1970: Double(record.time)))] else { continue }
            let use = record.use
            let cost = AIPrices.cost(model: name, use: use, fast: record.flags & AIHistoryRecord.fast != 0,
                                     usRegion: record.flags & AIHistoryRecord.usRegion != 0)
            let amount = AIHistoryAmount(tokens: use.total, cost: cost ?? 0)
            days[i].amounts[source, default: AIHistoryAmount()] = days[i].amounts[source, default: AIHistoryAmount()] + amount
            var model = models["\(source.rawValue)/\(name)"] ?? AIHistoryModel(name: name, source: source)
            model.amount = model.amount + amount
            model.priced = cost != nil
            models[model.id] = model
        }

        if changed {
            cache.files = kept
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            if let data = try? encoder.encode(cache) {
                try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
            }
        }
        return AIHistorySnapshot(days: days, models: models.values.sorted {
            ($0.amount.cost, $0.amount.tokens, $1.id) > ($1.amount.cost, $1.amount.tokens, $0.id)
        }, sessions: sessions)
    }

    /// The session identifier is in the path: `<project>/<id>.jsonl` or `<project>/<id>/subagents/…`
    /// in Claude Code, `rollout-<date>-<id>.jsonl` in Codex. It comes out as `AgentStore` stores it.
    private static func sessionID(_ path: String, _ source: AIHistorySource) -> String? {
        // The project folder may have a UUID in its name, which is not the session's.
        let path = source == .claude ? path.split(separator: "/").dropFirst().joined(separator: "/") : path
        return path.range(of: "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", options: .regularExpression)
            .map { (source == .codex ? "codex-" : "") + path[$0] }
    }

    private static func encode(_ records: [AIHistoryRecord]) -> Data { records.withUnsafeBytes { Data($0) } }

    private static func decode(_ data: Data) -> [AIHistoryRecord] {
        let count = data.count / MemoryLayout<AIHistoryRecord>.stride
        guard count > 0 else { return [] }
        return [AIHistoryRecord](unsafeUninitializedCapacity: count) { buffer, initialized in
            _ = data.withUnsafeBytes { memcpy(buffer.baseAddress!, $0.baseAddress!, count * MemoryLayout<AIHistoryRecord>.stride) }
            initialized = count
        }
    }

    // MARK: One file

    private static func read(_ url: URL, into cached: CachedFile, since cutoff: UInt32) -> CachedFile {
        var file = cached
        guard let handle = try? FileHandle(forReadingFrom: url) else { return file }
        defer { try? handle.close() }
        var records = decode(file.records)
        var byKey: [UInt64: Int] = [:]
        for (i, record) in records.enumerated() { byKey[record.key] = i }

        func add(_ record: AIHistoryRecord, model: String) {
            guard record.time >= cutoff else { return }
            var record = record
            if let known = file.models.firstIndex(of: model) {
                record.model = UInt16(known)
            } else {
                guard file.models.count < Int(UInt16.max) else { return }
                record.model = UInt16(file.models.count)
                file.models.append(model)
            }
            if let i = byKey[record.key] {
                if record.output > records[i].output {
                    record.time = records[i].time
                    records[i] = record
                }
            } else {
                byKey[record.key] = records.count
                records.append(record)
            }
        }

        let needles = file.source == .claude ? ["\"usage\""] : ["\"token_count\"", "\"turn_context\"", "\"thread_settings_applied\""]
        file.offset = lines(handle, from: file.offset, containing: needles) { line in
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            switch file.source {
            case .claude:
                if let (record, model) = claudeRecord(json) { add(record, model: model) }
            case .codex:
                let payload = json["payload"] as? [String: Any] ?? [:]
                if json["type"] as? String == "turn_context" {
                    if let model = payload["model"] as? String { file.model = model }
                } else if payload["type"] as? String == "thread_settings_applied" {
                    let settings = payload["thread_settings"] as? [String: Any] ?? [:]
                    let tier = settings["service_tier"] as? String
                    file.fast = tier == "priority" || tier == "fast"
                    if let model = settings["model"] as? String { file.model = model }
                } else if let record = codexRecord(json, fast: file.fast) {
                    add(record, model: file.model ?? "?")
                }
            }
        }
        file.records = encode(records)
        return file
    }

    private static func count(_ value: Any?) -> UInt32 {
        UInt32(min(max(0, AIUsageAPI.number(value) ?? 0), Double(UInt32.max)))
    }

    private static func claudeRecord(_ json: [String: Any]) -> (AIHistoryRecord, String)? {
        guard json["type"] as? String == "assistant",
              let message = json["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String, model != "<synthetic>",
              let stamp = CodexRolloutParser.date(json["timestamp"] as? String) else { return nil }
        var record = AIHistoryRecord()
        record.time = UInt32(max(0, stamp.timeIntervalSince1970))
        let id = message["id"] as? String ?? json["uuid"] as? String ?? UUID().uuidString
        record.key = hash("claude|\(id)|\(json["requestId"] as? String ?? "")")
        record.input = count(usage["input_tokens"])
        record.cacheRead = count(usage["cache_read_input_tokens"])
        record.output = count(usage["output_tokens"])
        if let writes = usage["cache_creation"] as? [String: Any] {
            record.write5m = count(writes["ephemeral_5m_input_tokens"])
            record.write1h = count(writes["ephemeral_1h_input_tokens"])
        } else {
            record.write5m = count(usage["cache_creation_input_tokens"])
        }
        if usage["speed"] as? String == "fast" { record.flags |= AIHistoryRecord.fast }
        if usage["inference_geo"] as? String == "us" { record.flags |= AIHistoryRecord.usRegion }
        guard record.use.total > 0 else { return nil }
        return (record, model)
    }

    /// Each `token_count` carries the usage of the last request and the session total. The total identifies
    /// the response: an event repeated, or copied to a forked session, counts once.
    private static func codexRecord(_ json: [String: Any], fast: Bool) -> AIHistoryRecord? {
        guard let payload = json["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let info = payload["info"] as? [String: Any],
              let last = info["last_token_usage"] as? [String: Any],
              let total = info["total_token_usage"] as? [String: Any],
              let stamp = CodexRolloutParser.date(json["timestamp"] as? String) else { return nil }
        var record = AIHistoryRecord()
        record.time = UInt32(max(0, stamp.timeIntervalSince1970))
        record.key = hash(["input_tokens", "cached_input_tokens", "output_tokens"].map { "\(count(total[$0]))" }
            .joined(separator: "|") + "|\(count(last["total_tokens"]))")
        // In Codex, the input already includes what came from the cache and what was written to it.
        let input = count(last["input_tokens"])
        record.cacheRead = min(input, count(last["cached_input_tokens"]))
        record.write5m = min(input - record.cacheRead, count(last["cache_write_input_tokens"]))
        record.input = input - record.cacheRead - record.write5m
        record.output = count(last["output_tokens"])
        if fast { record.flags |= AIHistoryRecord.fast }
        guard record.use.total > 0 else { return nil }
        return record
    }

    /// FNV-1a: Swift's `Hasher` changes on every run, and the key goes into the cache.
    private static func hash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }

    /// Delivers the complete lines that contain one of the snippets, from `offset`, and returns how far
    /// it read. Searches the bytes, without building text: almost everything in the logs is irrelevant lines.
    private static func lines(_ handle: FileHandle, from offset: UInt64, containing needles: [String],
                              _ body: (Data) -> Void) -> UInt64 {
        guard (try? handle.seek(toOffset: offset)) != nil else { return offset }
        let needles = needles.map { Array($0.utf8) }
        var position = offset
        var pending = Data()
        /// How much of the start of `pending` is already known to have no line ending.
        var searched = 0
        var more = true
        while more {
            autoreleasepool {
                guard let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty else { more = false; return }
                pending.append(chunk)
                var consumed = 0
                pending.withUnsafeBytes { buffer in
                    guard let base = buffer.baseAddress else { return }
                    var from = searched
                    while let newline = memchr(base + from, 0x0A, buffer.count - from) {
                        let end = base.distance(to: UnsafeRawPointer(newline))
                        let length = end - consumed
                        if needles.contains(where: { memmem(base + consumed, length, $0, $0.count) != nil }) {
                            body(Data(bytes: base + consumed, count: length))
                        }
                        consumed = end + 1
                        from = consumed
                    }
                }
                if consumed > 0 {
                    position += UInt64(consumed)
                    pending = Data(pending.dropFirst(consumed))
                }
                searched = pending.count
            }
        }
        return position
    }
}

// MARK: Store

@MainActor
final class AIHistoryStore: ObservableObject {
    static let shared = AIHistoryStore()

    enum Metric: String, CaseIterable { case cost, tokens }

    @Published var showingHistory = false {
        didSet { if showingHistory { refresh() } }
    }
    @Published var metric = Metric(rawValue: UserDefaults.standard.string(forKey: "aiHistoryMetric") ?? "") ?? .cost {
        didSet { UserDefaults.standard.set(metric.rawValue, forKey: "aiHistoryMetric") }
    }
    @Published private(set) var snapshot: AIHistorySnapshot?
    @Published private(set) var scanning = false
    @Published private(set) var progress = 0.0

    private let queue = DispatchQueue(label: "MeuDock.ai-history", qos: .userInitiated)
    private var scanned: Date?

    private var viewers = 0
    private var timer: Timer?

    /// While today's widget or the advanced panel are visible, rereads every five minutes.
    func attach() {
        viewers += 1
        if timer == nil {
            let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        refresh()
    }

    func detach() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { timer?.invalidate(); timer = nil }
    }

    /// Rereads if more than a minute has passed, or if the day changed.
    func refresh(force: Bool = false) {
        guard !scanning else { return }
        if AIUsageStore.sample { snapshot = Self.sample(); return }
        if !force, let scanned, Date().timeIntervalSince(scanned) < 60, Calendar.current.isDateInToday(scanned) { return }
        scanning = true
        progress = 0
        queue.async {
            let started = Date()
            let result = AIHistoryScanner.scan { fraction in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.progress = max(self.progress, fraction) } }
            }
            if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil {
                Self.log(result, seconds: Date().timeIntervalSince(started))
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.snapshot = result
                    self.scanned = started
                    self.scanning = false
                }
            }
        }
    }

    private nonisolated static func log(_ snapshot: AIHistorySnapshot, seconds: Double) {
        NSLog("AI history in %.1f s: %lld tokens, US$ %.2f (today %lld, US$ %.2f)", seconds,
              snapshot.total.tokens, snapshot.total.cost, snapshot.today.tokens, snapshot.today.cost)
        for model in snapshot.models {
            NSLog("AI history: %@ %@ %lld tokens, US$ %.2f%@", model.source.title, model.name, model.amount.tokens,
                  model.amount.cost, model.priced ? "" : " (no price)")
        }
    }

    private static func sample() -> AIHistorySnapshot {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = (0..<AIHistoryScanner.dayCount).map { i -> AIHistoryDay in
            let claude = [40, 62, 18, 0, 5, 71, 90, 55, 33, 48][i % 10]
            let codex = [10, 0, 22, 8, 30, 12, 0][i % 7]
            return AIHistoryDay(date: calendar.date(byAdding: .day, value: i - AIHistoryScanner.dayCount + 1, to: today) ?? today,
                                amounts: [.claude: AIHistoryAmount(tokens: claude * 1_300_000, cost: Double(claude) * 0.82),
                                          .codex: AIHistoryAmount(tokens: codex * 900_000, cost: Double(codex) * 0.61)])
        }
        func sum(_ source: AIHistorySource) -> AIHistoryAmount {
            days.reduce(AIHistoryAmount()) { $0 + ($1.amounts[source] ?? AIHistoryAmount()) }
        }
        let claude = sum(.claude), codex = sum(.codex)
        return AIHistorySnapshot(days: days, models: [
            AIHistoryModel(name: "claude-opus-5-6", source: .claude, amount: claude),
            AIHistoryModel(name: "gpt-6.3-astra", source: .codex, amount: codex),
            AIHistoryModel(name: "codex-auto-review", source: .codex, amount: AIHistoryAmount(tokens: 2_400_000), priced: false),
        ], sessions: ["sample-a": AIHistoryAmount(tokens: 12_400_000, cost: 8.3), "sample-b": AIHistoryAmount(tokens: 940_000, cost: 0.71)])
    }
}

// MARK: Panel

struct AIHistoryView: View {
    @ObservedObject private var store = AIHistoryStore.shared
    /// Day under the mouse in the chart.
    @State private var hovered: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let snapshot = store.snapshot {
                if snapshot.total.tokens == 0 {
                    Text("No usage in the last 30 days in the Claude Code and Codex logs.")
                        .dockFont(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    content(snapshot)
                }
            }
            if store.scanning {
                if store.snapshot == nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reading this Mac’s logs…").dockFont(.callout)
                        ProgressView(value: min(1, store.progress))
                        Text("The first time it reads 30 days of sessions; after that, only what’s new.")
                            .dockFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .onAppear { store.refresh() }
    }

    @ViewBuilder
    private func content(_ snapshot: AIHistorySnapshot) -> some View {
        HStack(alignment: .top, spacing: 0) {
            stat(String(localized: "Today"), value: AIFormat.money(snapshot.today.cost), detail: AIFormat.tokens(snapshot.today.tokens))
            stat(String(localized: "30 days"), value: AIFormat.money(snapshot.total.cost), detail: AIFormat.tokens(snapshot.total.tokens))
            stat(String(localized: "Daily average"), value: AIFormat.money(snapshot.total.cost / Double(AIHistoryScanner.dayCount)),
                 detail: AIFormat.tokens(snapshot.total.tokens / AIHistoryScanner.dayCount))
        }
        VStack(alignment: .leading, spacing: 8) {
            Picker("Chart", selection: $store.metric) {
                Text("Cost").tag(AIHistoryStore.Metric.cost)
                Text("Tokens").tag(AIHistoryStore.Metric.tokens)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            chart(snapshot)
            legend(snapshot)
        }
        VStack(alignment: .leading, spacing: 4) {
            Text("By model, in 30 days").dockFont(.caption).foregroundStyle(.secondary)
            ForEach(snapshot.models.prefix(5)) { model in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: model.source.provider.symbol).foregroundStyle(model.source.provider.color).frame(width: 14)
                    Text(model.name).dockFont(.callout).lineLimit(1)
                    Spacer()
                    Text(AIFormat.tokens(model.amount.tokens)).dockFont(.caption).foregroundStyle(.secondary)
                    Text(model.priced ? AIFormat.money(model.amount.cost) : String(localized: "no price"))
                        .dockFont(.callout.weight(.semibold))
                        .monospacedDigit()
                        .frame(minWidth: 82, alignment: .trailing)
                }
            }
            if snapshot.models.count > 5 {
                Text("and \(snapshot.models.count - 5) more").dockFont(.caption).foregroundStyle(.secondary)
            }
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("Estimated from public API prices as of \(AIPrices.checked). On a subscription, it isn’t what you pay.")
            if !snapshot.unpriced.isEmpty {
                Text("Not in the cost, no price in the table: \(snapshot.unpriced.map(\.name).joined(separator: ", ")).")
            }
        }
        .dockFont(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func stat(_ title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).dockFont(.caption).foregroundStyle(.secondary)
            Text(value).dockFont(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text("\(detail) tokens").dockFont(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func value(_ amount: AIHistoryAmount) -> Double {
        store.metric == .cost ? amount.cost : Double(amount.tokens)
    }

    private func text(_ amount: AIHistoryAmount) -> String {
        store.metric == .cost ? AIFormat.money(amount.cost) : AIFormat.tokens(amount.tokens)
    }

    private func chart(_ snapshot: AIHistorySnapshot) -> some View {
        Chart {
            ForEach(snapshot.days) { day in
                ForEach(AIHistorySource.allCases, id: \.self) { source in
                    BarMark(x: .value("Day", day.date, unit: .day), y: .value("Total", value(day.amounts[source] ?? AIHistoryAmount())))
                        .foregroundStyle(source.provider.color)
                        .opacity(hovered == nil || hovered == day.date ? 1 : 0.4)
                }
            }
        }
        .chartXAxis {
            // One date per week starting from the first: the last is far from the edge and doesn't get cut off.
            AxisMarks(values: stride(from: 0, to: snapshot.days.count - 3, by: 7).map { snapshot.days[$0].date }) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated).locale(L10n.locale))
            }
        }
        .chartYAxis {
            AxisMarks { mark in
                AxisGridLine()
                AxisValueLabel {
                    if let number = mark.as(Double.self) {
                        // With little usage the marks fall below a dollar: without cents, they would all read "US$ 0".
                        Text(store.metric == .cost ? "US$ " + number.formatted(.number.precision(.fractionLength(0...2)).locale(L10n.locale))
                             : AIFormat.tokens(Int(number)))
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let point) = phase, let frame = proxy.plotFrame,
                              let date: Date = proxy.value(atX: point.x - geometry[frame].origin.x) else { hovered = nil; return }
                        let day = Calendar.current.startOfDay(for: date)
                        hovered = snapshot.days.contains { $0.date == day } ? day : nil
                    }
            }
        }
        .frame(height: 140)
    }

    /// Legend; with the mouse over a day, its numbers.
    private func legend(_ snapshot: AIHistorySnapshot) -> some View {
        let day = snapshot.days.first { $0.date == hovered }
        return HStack(spacing: 10) {
            Text(day.map { $0.date.formatted(.dateTime.day().month(.abbreviated).locale(L10n.locale)) } ?? String(localized: "30 days"))
                .fontWeight(.medium)
            Spacer()
            ForEach(AIHistorySource.allCases, id: \.self) { source in
                let amount = day.map { $0.amounts[source] ?? AIHistoryAmount() }
                    ?? snapshot.days.reduce(AIHistoryAmount()) { $0 + ($1.amounts[source] ?? AIHistoryAmount()) }
                HStack(spacing: 4) {
                    Circle().fill(source.provider.color).frame(width: 7, height: 7)
                    Text("\(source.title) \(text(amount))")
                }
            }
        }
        .dockFont(.caption)
        .monospacedDigit()
    }
}
