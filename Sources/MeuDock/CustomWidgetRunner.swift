import Darwin
import Foundation

/// Runs a widget's command in the login shell, in its own process group: the timeout (or quitting
/// MeuDock) also takes down whatever the command has spawned.
final class CustomCommand {
    struct Result {
        var output = ""
        var errorOutput = ""
        var exitCode: Int32 = -1
        var timedOut = false
        var launchFailed = false
    }

    private static let lock = NSLock()
    private static var groups: Set<pid_t> = []
    private static var quitting = false
    private static let limit = 256 * 1024

    private var pid: pid_t = 0
    private var finished = false

    /// Ends everything still running (when quitting the app).
    static func killAll() {
        lock.lock(); defer { lock.unlock() }
        quitting = true
        for group in groups { kill(-group, SIGKILL) }
        groups.removeAll()
    }

    func cancel() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        finished = true
        if pid > 0, Self.groups.contains(pid) { kill(-pid, SIGKILL) }
    }

    /// `completion` arrives on the main thread; it isn't called if the command is canceled.
    func run(_ command: String, in folder: URL, env: [String: String], timeout: TimeInterval,
             completion: @escaping (Result) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result = self.execute(command, in: folder, env: env, timeout: timeout)
            DispatchQueue.main.async {
                Self.lock.lock()
                let cancelled = self.finished
                Self.lock.unlock()
                if !cancelled { completion(result) }
            }
        }
    }

    private func execute(_ command: String, in folder: URL, env: [String: String], timeout: TimeInterval) -> Result {
        var result = Result()
        var out: [Int32] = [0, 0], err: [Int32] = [0, 0]
        guard pipe(&out) == 0 else { result.launchFailed = true; return result }
        guard pipe(&err) == 0 else { close(out[0]); close(out[1]); result.launchFailed = true; return result }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addchdir_np(&actions, folder.path)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, err[1], STDERR_FILENO)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        // The app ignores SIGTERM/SIGINT/SIGHUP to handle them by source; the child goes back to the default.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let shell = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_shell) } ?? "/bin/zsh"
        var environment = ProcessInfo.processInfo.environment
        let path = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + path
        environment.merge(env) { _, new in new }
        let argv: [UnsafeMutablePointer<CChar>?] = [shell, "-l", "-c", command].map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            (argv + envp).forEach { free($0) }
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }

        Self.lock.lock()
        var child: pid_t = 0
        let status = finished || Self.quitting ? ECANCELED : posix_spawn(&child, shell, &actions, &attributes, argv, envp)
        if status == 0 { pid = child; Self.groups.insert(child) }
        Self.lock.unlock()
        close(out[1]); close(err[1])
        guard status == 0 else { close(out[0]); close(err[0]); result.launchFailed = true; return result }

        var buffers = [Data(), Data()]
        var open = [true, true]
        let descriptors = [out[0], err[0]]
        for descriptor in descriptors { _ = fcntl(descriptor, F_SETFL, O_NONBLOCK) }
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        func drain() {
            for i in 0..<2 where open[i] {
                while true {
                    let count = read(descriptors[i], &chunk, chunk.count)
                    if count > 0 {
                        buffers[i].append(contentsOf: chunk.prefix(min(count, Self.limit - buffers[i].count)))
                        // Full: return to the loop so the timeout applies (a `yes` never ends). The pipe stays
                        // open and the excess is discarded, otherwise a large stderr would block the command.
                        if buffers[i].count >= Self.limit { break }
                    } else {
                        if count == 0 || (errno != EAGAIN && errno != EINTR) { open[i] = false }
                        break
                    }
                }
            }
        }

        let deadline = Date().addingTimeInterval(timeout)
        var exitStatus: Int32 = 0
        var exited = false
        while !exited {
            var polls = (0..<2).map { pollfd(fd: open[$0] ? descriptors[$0] : -1, events: Int16(POLLIN), revents: 0) }
            _ = poll(&polls, 2, 50)
            drain()
            if waitpid(child, &exitStatus, WNOHANG) == child {
                exited = true
            } else if Date() > deadline || buffers[0].count >= Self.limit {
                result.timedOut = Date() > deadline
                kill(-child, SIGKILL)
                waitpid(child, &exitStatus, 0)
                exited = true
            }
        }
        drain()
        // A child left in the background would hold the pipes and keep running.
        Self.lock.lock()
        kill(-child, SIGKILL)
        Self.groups.remove(child)
        Self.lock.unlock()
        close(out[0]); close(err[0])

        result.output = String(decoding: buffers[0], as: UTF8.self)
        result.errorOutput = String(decoding: buffers[1], as: UTF8.self)
        // Exited normally: the code is in the second byte; killed by a signal counts as failure.
        result.exitCode = (exitStatus & 0x7f) == 0 ? (exitStatus >> 8) & 0xff : 128 + (exitStatus & 0x7f)
        return result
    }
}
