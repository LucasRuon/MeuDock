import Foundation

// Codex reset credits (F10.10.4) via `codex app-server`, the CLI's official protocol: one
// line of JSON per message on input and output. Each request starts the process, introduces itself, makes
// the call and shuts it down. The login is Codex's own: MeuDock does not touch the token.
//
// Any `MEUDOCK_*` variable in the environment makes the real `codex` unreachable. To test, with
// `MEUDOCK_DEBUG`, `MEUDOCK_CODEX_APPSERVER=/script` swaps the program for a fake server.

struct CodexResetCredits: Equatable {
    struct Credit: Equatable {
        var id: String
        var expiresAt: Date?
    }
    var available: Int
    /// Comes empty when the server only reports the count.
    var credits: [Credit]

    /// The one that expires first.
    var next: Credit? { credits.min { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) } }
}

enum CodexResetOutcome: String {
    case reset, nothingToReset, noCredit, alreadyRedeemed
}

enum CodexAppServerError: Error {
    /// Test mode without a fake server.
    case blocked
    case notInstalled
    case failed(String)
}

enum CodexAppServer {
    static func executable(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
        let files = FileManager.default
        if environment.keys.contains(where: { $0.hasPrefix("MEUDOCK_") }) {
            guard environment["MEUDOCK_DEBUG"] != nil, let fake = environment["MEUDOCK_CODEX_APPSERVER"],
                  files.isExecutableFile(atPath: fake) else { throw CodexAppServerError.blocked }
            return fake
        }
        let home = files.homeDirectoryForCurrentUser.path
        let candidates = [home + "/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                          "/Applications/Codex.app/Contents/Resources/codex"]
        guard let path = candidates.first(where: { files.isExecutableFile(atPath: $0) }) else { throw CodexAppServerError.notInstalled }
        return path
    }

    static func read() throws -> CodexResetCredits? {
        let result = try call("account/rateLimits/read", params: nil)
        guard let summary = result["rateLimitResetCredits"] as? [String: Any],
              let available = summary["availableCount"] as? Int else { return nil }
        let credits = (summary["credits"] as? [[String: Any]] ?? []).compactMap { item -> CodexResetCredits.Credit? in
            guard let id = item["id"] as? String, item["status"] as? String == "available" else { return nil }
            return .init(id: id, expiresAt: (item["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0) })
        }
        return CodexResetCredits(available: available, credits: credits)
    }

    /// Spends a credit. The caller keeps `key` and repeats it while it does not know the result.
    static func consume(creditID: String?, key: String) throws -> CodexResetOutcome {
        var params = ["idempotencyKey": key]
        if let creditID { params["creditId"] = creditID }
        let result = try call("account/rateLimitResetCredit/consume", params: params)
        guard let outcome = (result["outcome"] as? String).flatMap(CodexResetOutcome.init(rawValue:)) else {
            throw CodexAppServerError.failed("outcome")
        }
        return outcome
    }

    private static func call(_ method: String, params: [String: String]?) throws -> [String: Any] {
        let path = try executable()
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [URL(fileURLWithPath: path).deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                               environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // If the process dies, writing to it becomes an error instead of a SIGPIPE that takes down the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }

        let deadline = Date().addingTimeInterval(30)
        var buffer = Data()

        func send(_ message: [String: Any]) throws {
            var data = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }

        /// Reads until the response to request `id`; notifications and other messages are ignored.
        func response(_ id: Int) throws -> [String: Any] {
            while true {
                while let end = buffer.firstIndex(of: 10) {
                    let line = buffer[buffer.startIndex..<end]
                    buffer = Data(buffer[buffer.index(after: end)...])
                    guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          message["id"] as? Int == id, message["method"] == nil else { continue }
                    if let error = message["error"] as? [String: Any] {
                        throw CodexAppServerError.failed(error["message"] as? String ?? "error")
                    }
                    return message["result"] as? [String: Any] ?? [:]
                }
                let left = deadline.timeIntervalSinceNow
                var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                guard left > 0, poll(&descriptor, 1, Int32(left * 1000)) > 0 else { throw CodexAppServerError.failed("timeout") }
                var chunk = [UInt8](repeating: 0, count: 65536)
                let count = Darwin.read(descriptor.fd, &chunk, chunk.count)
                guard count > 0, buffer.count < 4_000_000 else { throw CodexAppServerError.failed("closed") }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }

        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "MeuDock", "title": "MeuDock", "version": "1.0"]]])
        _ = try response(1)
        try send(["method": "initialized"])
        var request: [String: Any] = ["id": 2, "method": method]
        if let params { request["params"] = params }
        try send(request)
        return try response(2)
    }
}
