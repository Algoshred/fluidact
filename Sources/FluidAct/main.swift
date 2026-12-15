import AppKit
import FluidActCore

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--mcp-bridge" { runBridge(arguments[2]) }
if arguments.count == 3, arguments[1] == "--ask" { runInTerminal(arguments[2]) }
if arguments.count >= 3, arguments[1] == "--wake-test" { testWake(arguments[2], name: arguments.dropFirst(3).first, learned: Array(arguments.dropFirst(4))) }
if arguments.count == 3, arguments[1] == "--transcribe" { transcribeFile(arguments[2]) }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
