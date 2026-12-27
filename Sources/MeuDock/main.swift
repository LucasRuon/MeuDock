import AppKit

// Agent hook (F6.2 and F6.3.2): `MeuDock --agent-hook <agent> [--observe]`, run by Claude Code, Codex etc.
if let index = CommandLine.arguments.firstIndex(of: "--agent-hook") {
    let args = CommandLine.arguments
    AgentHookClient.run(agent: index + 1 < args.count ? args[index + 1] : "claude", observe: args.contains("--observe"))
}

// `meudock widget …` (F10.8): the script installed in PATH calls the binary with `--cli`.
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--cli" {
    MeuDockCLI.run(Array(CommandLine.arguments.dropFirst(2)))
}

// `MeuDock --restore-native-dock` brings Apple's Dock back if the app has hung.
if CommandLine.arguments.contains("--restore-native-dock") {
    SystemSwitcher.restore()
    NativeDock.restore()
    exit(0)
}

// Called by the watchdog (`NativeDock.watch`) when MeuDock goes away.
if let index = CommandLine.arguments.firstIndex(of: "--restore-orphaned-dock") {
    if index + 1 < CommandLine.arguments.count, NativeDock.isOwner(CommandLine.arguments[index + 1]) {
        SystemSwitcher.restore()
        NativeDock.restore()
    }
    exit(0)
}

if let index = CommandLine.arguments.firstIndex(of: "--face-sheet"), index + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { FaceSheet.run(into: CommandLine.arguments[index + 1]) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
