import Darwin
import Foundation

// Hook side: the agent (Claude Code, Codex, Cursor…) runs `MeuDock --agent-hook <agent>` on each event,
// with the event JSON as input. The process reads where MeuDock is listening (file with port and key in
// Application Support), sends the event to 127.0.0.1 and prints the response, if any (only
// approval from the dock answers something). Any failure ends silently with code 0: without
// MeuDock open, the agent goes on as if the hook didn't exist.

enum AgentHookPaths {
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("MeuDock", isDirectory: true)
    }

    /// Port, key and pid of the MeuDock that is listening.
    static var endpointFile: URL { supportDirectory.appendingPathComponent("agent-hook.json") }
}

struct AgentHookEndpoint: Codable {
    let port: UInt16
    let token: String
    let pid: Int32
}

/// Processes above the hook (shell, claude, terminal), so MeuDock knows which process is the
/// session and which app is its terminal.
enum ProcessTree {
    static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 0 ? parent : nil
    }

    static func name(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            return URL(fileURLWithPath: String(cString: buffer)).lastPathComponent
        }
        return ""
    }

    /// From the current process's parent up to just before launchd.
    static func ancestors(of pid: pid_t = getpid(), limit: Int = 24) -> [pid_t] {
        var list: [pid_t] = []
        var current = pid
        while list.count < limit, let next = parent(of: current), next > 1 {
            list.append(next)
            current = next
        }
        return list
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}

enum AgentHookClient {
    /// Events that only inform: if MeuDock doesn't answer quickly, the hook gives up.
    static let quickTimeout: TimeInterval = 2

    static func run(agent: String, observe: Bool) -> Never {
        // Antigravity expects a JSON object in every response; the others accept empty output.
        let nothing = agent == "antigravity" ? "{}\n" : ""
        func finish(_ output: Data = Data()) -> Never {
            FileHandle.standardOutput.write(output.isEmpty ? Data(nothing.utf8) : output)
            exit(0)
        }
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard !input.isEmpty,
              let fileData = try? Data(contentsOf: AgentHookPaths.endpointFile),
              let endpoint = try? JSONDecoder().decode(AgentHookEndpoint.self, from: fileData),
              ProcessTree.isAlive(endpoint.pid),
              let url = URL(string: "http://127.0.0.1:\(endpoint.port)/hook/\(agent)") else { finish() }

        // Approval and question wait for the user's answer; MeuDock decides how long.
        let waits = !observe
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: waits ? 3600 : quickTimeout)
        request.httpMethod = "POST"
        request.httpBody = input
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        if observe { request.setValue("observe", forHTTPHeaderField: "X-MeuDock-Mode") }
        request.setValue(ProcessTree.ancestors().map(String.init).joined(separator: ","), forHTTPHeaderField: "X-MeuDock-Ancestors")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForResource = waits ? 3600 : quickTimeout
        let session = URLSession(configuration: configuration)
        let done = DispatchSemaphore(value: 0)
        var output = Data()
        session.dataTask(with: request) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data { output = data }
            done.signal()
        }.resume()
        done.wait()
        finish(output)
    }
}
