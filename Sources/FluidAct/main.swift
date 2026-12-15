import AppKit
import FluidActCore

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--mcp-bridge" { runBridge(arguments[2]) }
if arguments.count == 3, arguments[1] == "--ask" { runInTerminal(arguments[2]) }
if arguments.count >= 3, arguments[1] == "--wake-test" { testWake(arguments[2], name: arguments.dropFirst(3).first, learned: Array(arguments.dropFirst(4))) }
if arguments.count == 3, arguments[1] == "--transcribe" { transcribeFile(arguments[2]) }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    #if DEBUG
    if arguments.count == 2, arguments[1] == "--presence" {
        print("idle seconds:", Int(Presence.idleSeconds), " on battery:", Presence.onBattery, " apps recording:", Presence.appsUsingMicrophone())
        exit(0)
    }
    if arguments.count == 4, arguments[1] == "--menu" { menuStats(arguments[2], arguments[3]); exit(0) }
    if arguments.count == 3, arguments[1] == "--look-stats" { lookStats(arguments[2]); exit(0) }
    if arguments.count == 2, arguments[1] == "--self-test" { selfTest(); exit(0) }
    if arguments.count == 3, arguments[1] == "--render" { renderScreens(arguments[2]); exit(0) }
    #endif
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
