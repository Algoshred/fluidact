import Foundation
import FluidActCore

/// Approves from the terminal. End of input counts as no.
final class TerminalApprover: Approver {
    func approve(_ r: ApprovalRequest) async -> Decision {
        print("\n\(r.title)\n\(r.detail)\nAllow? [y/N] ", terminator: "")
        fflush(stdout)
        return readLine()?.lowercased() == "y" ? .once : .deny
    }
    func cancelPending() {}
}

/// `FluidAct --ask "..."`: one request without the panel, for testing.
func runInTerminal(_ text: String) -> Never {
    do {
        let config = try Config.load()
        let tools = Tools(config: config, approver: TerminalApprover())
        tools.yolo = config.yoloActive()
        if tools.yolo { print("YOLO mode is on: routine actions run without asking.") }
        tools.onActivity = { print("\n→ \($0)") }
        var stop: () -> Void = {}
        let stopKey = StopKey { stop() }
        tools.stopKeyReady = { stopKey.isReady }
        let brain = try makePlanner(config, tools: tools) { event in
            switch event {
            case .text(let t): print(t, terminator: ""); fflush(stdout)
            case .finished(let error):
                print(error.map { "\nError: \($0)" } ?? "")
                tools.stopAll()
                exit(error == nil ? 0 : 1)
            }
        }
        stop = { tools.stopAll(); brain.stop() }
        brain.send(text)
        // Keep the main run loop alive; AppKit calls need it.
        withExtendedLifetime((brain, stopKey)) { RunLoop.main.run() }
        exit(0)
    } catch {
        print(error.localizedDescription)
        exit(1)
    }
}
