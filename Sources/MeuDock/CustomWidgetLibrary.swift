import CryptoKit
import Foundation

// User widgets: each one is a folder with a widget.json. Here are the manifest, the folder
// reading, the permission to run and the data format of a command.

/// The widget.json already checked, with the default values filled in.
struct CustomWidgetManifest: Equatable {
    enum Face: String { case web, native }

    var id: String
    var name: String
    var face: Face
    var icon: String
    var entry: String
    var panel: String?
    var panelWidth: Double
    /// nil: the height follows the page content.
    var panelHeight: Double?
    /// Width in the dock, in icons (1 to 3).
    var size: Int
    var command: String?
    var interval: TimeInterval
    var timeout: TimeInterval
    var env: [String: String]
    /// Addresses allowed for the page, already in Content-Security-Policy format.
    var network: [String]
}

struct ManifestError: Error { let message: String }

extension CustomWidgetManifest {
    private struct Raw: Decodable {
        var id: String?
        var name: String?
        var view: String?
        var icon: String?
        var entry: String?
        var panel: String?
        var panelWidth: Double?
        var panelHeight: Double?
        var size: Int?
        var command: String?
        var interval: Double?
        var timeout: Double?
        var env: [String: String]?
        var network: [String]?
    }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { "abcdefghijklmnopqrstuvwxyz0123456789-".contains($0) }
    }

    static func decode(_ data: Data, folder: URL) throws -> CustomWidgetManifest {
        let raw: Raw
        do { raw = try JSONDecoder().decode(Raw.self, from: data) }
        catch { throw ManifestError(message: String(localized: "widget.json isn't valid JSON or has a field of the wrong type.")) }

        let id = raw.id ?? folder.lastPathComponent.lowercased().replacingOccurrences(of: " ", with: "-")
        guard isValidID(id) else { throw ManifestError(message: String(localized: "The id \u{201C}\(id)\u{201D} can only have lowercase letters, numbers and hyphens.")) }

        func page(_ path: String) throws -> String {
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
                throw ManifestError(message: String(localized: "\u{201C}\(path)\u{201D} must be a file inside the widget folder."))
            }
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path) else {
                throw ManifestError(message: String(localized: "The file \u{201C}\(path)\u{201D} isn't in the folder."))
            }
            return path
        }

        let hasIndex = FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.html").path)
        let face: Face
        if let view = raw.view {
            guard let value = Face(rawValue: view) else { throw ManifestError(message: String(localized: "\u{201C}view\u{201D} is \u{201C}web\u{201D} or \u{201C}native\u{201D}.")) }
            face = value
        } else {
            face = raw.entry != nil || hasIndex ? .web : .native
        }
        let command = raw.command?.trimmingCharacters(in: .whitespacesAndNewlines)

        let network = try (raw.network ?? []).flatMap { entry -> [String] in
            var host = entry.lowercased()
            var schemes = ["https", "wss"]
            for scheme in schemes where host.hasPrefix(scheme + "://") {
                host.removeFirst(scheme.count + 3)
                schemes = [scheme]
            }
            if host.hasSuffix("/") { host.removeLast() }
            let pattern = "^(\\*\\.)?[a-z0-9-]+(\\.[a-z0-9-]+)*(:[0-9]{1,5})?$"
            guard host.range(of: pattern, options: .regularExpression) != nil else {
                throw ManifestError(message: String(localized: "\u{201C}\(entry)\u{201D} in \u{201C}network\u{201D} isn't an address (use \u{201C}api.example.com\u{201D})."))
            }
            return schemes.map { "\($0)://\(host)" }
        }

        return CustomWidgetManifest(
            id: id,
            name: raw.name.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) } ?? id,
            face: face,
            icon: raw.icon ?? "puzzlepiece.extension",
            entry: face == .web ? try page(raw.entry ?? "index.html") : "",
            panel: try raw.panel.map(page),
            panelWidth: min(max(raw.panelWidth ?? 340, 220), 640),
            panelHeight: raw.panelHeight.map { min(max($0, 120), 640) },
            size: min(max(raw.size ?? (face == .web ? 1 : 2), 1), 3),
            command: command?.isEmpty == false ? command : nil,
            interval: min(max(raw.interval ?? 300, 5), 86_400),
            timeout: min(max(raw.timeout ?? 15, 1), 120),
            env: raw.env ?? [:],
            network: network
        )
    }
}

/// A widget folder: the manifest (or the reason it has none) and the fingerprint of the contents.
struct CustomWidget: Equatable, Identifiable {
    let id: String
    let folder: URL
    var manifest: CustomWidgetManifest?
    var error: String?
    /// Changes when any file in the folder changes; empty if the folder can't be checked.
    var fingerprint: String = ""

    /// Only shows what scripts send: with no command and no page, there is nothing to allow.
    var runsNothing: Bool {
        guard let manifest else { return false }
        return manifest.command == nil && manifest.face == .native && manifest.panel == nil
    }
}

/// Reads the widgets folder. Used only on the main thread (like the dock's other stores).
enum CustomWidgetLibrary {
    static var directory: URL {
        if let path = ProcessInfo.processInfo.environment["MEUDOCK_WIDGETS_DIR"] { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeuDock/Widgets", isDirectory: true)
    }

    private(set) static var widgets: [CustomWidget] = scan()
    /// Cheap stamp (names, sizes and dates) so the fingerprint is recomputed only when something changed.
    private static var stamps: [String: (stamp: String, fingerprint: String, problem: String?)] = [:]

    static func widget(_ id: String) -> CustomWidget? { widgets.first { $0.id == id } }

    /// Re-reads the folder. Returns true if something changed.
    @discardableResult
    static func reload() -> Bool {
        let found = scan()
        guard found != widgets else { return false }
        widgets = found
        return true
    }

    private static func scan() -> [CustomWidget] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        var result: [CustomWidget] = []
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            // Fingerprint before reading the manifest: if the folder changes midway, permission granted to the old
            // fingerprint doesn't apply to the new contents.
            let print = fingerprint(of: folder)
            // Only with id characters: without this, a folder like "Meu_Widget" would vanish without showing the error.
            let fallback = String(folder.lastPathComponent.lowercased().map { CustomWidgetManifest.isValidID(String($0)) ? $0 : "-" }.prefix(64))
            var widget = CustomWidget(id: fallback, folder: folder)
            if let data = try? Data(contentsOf: folder.appendingPathComponent("widget.json")) {
                do {
                    let manifest = try CustomWidgetManifest.decode(data, folder: folder)
                    widget = CustomWidget(id: manifest.id, folder: folder, manifest: manifest)
                } catch {
                    widget.error = (error as? ManifestError)?.message ?? String(localized: "widget.json couldn't be read.")
                }
            } else {
                widget.error = String(localized: "widget.json is missing.")
            }
            guard CustomWidgetManifest.isValidID(widget.id), !result.contains(where: { $0.id == widget.id }) else { continue }
            widget.fingerprint = print.fingerprint
            if let problem = print.problem { widget.manifest = nil; widget.error = problem }
            result.append(widget)
        }
        return result
    }

    /// SHA-256 of all files in the folder. Symbolic links and huge folders are rejected:
    /// without checking the whole contents, the permission would be worthless.
    static func fingerprint(of folder: URL) -> (fingerprint: String, problem: String?) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey]
        let root = folder.resolvingSymlinksInPath().path
        // Relative paths come from the enumerator itself: cutting the prefix by hand fails with /private in the
        // way.
        guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root, isDirectory: true), includingPropertiesForKeys: Array(keys),
                                                          options: [.producesRelativePathURLs]) else {
            return ("", String(localized: "The folder couldn't be read."))
        }
        var files: [(path: String, url: URL)] = []
        var stamp = ""
        var total = 0
        var entries = 0
        for case let url as URL in walker {
            entries += 1
            if entries > 500 { return ("", String(localized: "The folder has too many files (the limit is 500).")) }
            guard url.lastPathComponent != ".DS_Store" else { continue }
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true { return ("", String(localized: "The folder has a symbolic link (\(url.lastPathComponent)); put the actual file there.")) }
            guard values?.isRegularFile == true else { continue }
            total += values?.fileSize ?? 0
            if total > 10_000_000 { return ("", String(localized: "The folder is over 10 MB.")) }
            let path = url.relativePath
            files.append((path, url))
            // The attribute date (ctime) can't be forged: it catches a swap that keeps size and modification date.
            stamp += "\(path)|\(values?.fileSize ?? 0)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(values?.attributeModificationDate?.timeIntervalSince1970 ?? 0)\n"
        }
        if let cached = stamps[root], cached.stamp == stamp { return (cached.fingerprint, cached.problem) }
        var hash = SHA256()
        for file in files.sorted(by: { $0.path < $1.path }) {
            guard let data = try? Data(contentsOf: file.url) else { return ("", String(localized: "Couldn't read \(file.url.lastPathComponent).")) }
            // The size separates one file from the next: without it, one's contents could "pass" into the next one's
            // name.
            hash.update(data: Data("\(file.path)\u{0}\(data.count)\u{0}".utf8))
            hash.update(data: data)
        }
        let result = hash.finalize().map { String(format: "%02x", $0) }.joined()
        stamps[root] = (stamp, result, nil)
        return (result, nil)
    }

    // MARK: Permission

    private static let approvalsKey = "customWidgetApprovals"

    private static var approvals: [String: String] {
        UserDefaults.standard.dictionary(forKey: approvalsKey) as? [String: String] ?? [:]
    }

    /// Only runs what the user allowed exactly as it is now.
    static func isApproved(_ widget: CustomWidget) -> Bool {
        !widget.fingerprint.isEmpty && (widget.runsNothing || approvals[widget.folder.path] == widget.fingerprint)
    }

    /// Was allowed once, but the folder changed afterwards.
    static func changedSinceApproval(_ widget: CustomWidget) -> Bool {
        approvals[widget.folder.path] != nil && !isApproved(widget)
    }

    static func setApproved(_ widget: CustomWidget, _ approved: Bool) {
        var all = approvals
        all[widget.folder.path] = approved ? widget.fingerprint : nil
        UserDefaults.standard.set(all, forKey: approvalsKey)
    }

    // MARK: Examples

    /// Copies the examples that are not in the folder yet; never writes over one.
    static func installExamples() {
        guard let source = Bundle.main.resourceURL?.appendingPathComponent("WidgetExamples") else { return }
        installExamples(from: source, into: directory, language: L10n.language)
    }

    /// `source` holds one set of examples per interface language (`en`, `pt`).
    static func installExamples(from source: URL, into destination: URL, language: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let examples = (try? fm.contentsOfDirectory(at: source.appendingPathComponent(language),
                                                    includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for example in examples {
            let target = destination.appendingPathComponent(example.lastPathComponent)
            if !fm.fileExists(atPath: target.path) { try? fm.copyItem(at: example, to: target) }
        }
    }
}

/// What a command showed, in the native card format.
struct CustomWidgetCardData: Equatable {
    enum Status: String { case success, failure, running, warning, neutral }
    struct Field: Equatable { var label: String; var value: String }

    var text: String?
    var subtitle: String?
    var status: Status?
    var icon: String?
    var progress: Double?
    var url: URL?
    var fields: [Field] = []

    init(_ json: [String: Any]) {
        func string(_ value: Any?) -> String? {
            if let text = value as? String { return text.isEmpty ? nil : String(text.prefix(300)) }
            if let number = value as? NSNumber { return number.stringValue }
            return nil
        }
        text = string(json["text"]) ?? string(json["error"])
        subtitle = string(json["subtitle"])
        status = (json["status"] as? String).flatMap(Status.init) ?? (json["error"] != nil ? .failure : nil)
        icon = json["icon"] as? String
        if let value = (json["progress"] as? NSNumber)?.doubleValue, value.isFinite { progress = min(max(value, 0), 1) }
        if let link = (json["url"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(link.scheme?.lowercased()) { url = link }
        fields = (json["fields"] as? [[String: Any]] ?? []).prefix(12).compactMap { field in
            guard let label = string(field["label"]), let value = string(field["value"]) else { return nil }
            return Field(label: label, value: value)
        }
    }

    /// Turns the command output into an object: JSON as it came, or the first line as text.
    static func parse(output: String, exitCode: Int32, errorOutput: String) -> [String: Any] {
        let clean = output
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = clean.data(using: .utf8), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return json
        }
        if exitCode != 0 {
            let message = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            let last = message.split(separator: "\n").last.map(String.init) ?? clean.split(separator: "\n").last.map(String.init)
            return ["error": last ?? String(localized: "The command exited with code \(exitCode).")]
        }
        var lines = clean.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard !lines.isEmpty else { return [:] }
        var json: [String: Any] = ["text": lines.removeFirst()]
        if !lines.isEmpty { json["subtitle"] = lines.joined(separator: " · ") }
        return json
    }
}
