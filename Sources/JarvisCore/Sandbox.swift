import Foundation

/// Runs a command in a macOS sandbox: it can write only to the project folders and caches, cannot use the
/// network, read common secrets, or control other apps. Children inherit the limits.
public struct Sandbox {
    let roots: [String]
    let app: String

    public init(config: Config, app: String = Bundle.main.bundlePath) {
        roots = config.projectRoots.map(Policy.resolve)
        self.app = Policy.resolve(app)
    }

    /// The kernel compares real paths, and Foundation shortens /private/var to /var.
    static func real(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    var profile: String {
        let home = Policy.resolve(NSHomeDirectory())
        func paths(_ list: [String]) -> String { list.map { "(subpath \(Sandbox.quote(Sandbox.real($0))))" }.joined(separator: " ") }
        func inHome(_ list: [String]) -> [String] { list.map { home + "/" + $0 } }
        let writable = roots + ["/private/tmp", "/private/var/folders", "/dev/fd"]
            + inHome(["Library/Caches", "Library/Developer/Xcode/DerivedData", ".cache", ".npm"])
        let secret = inHome([".ssh", ".aws", ".gnupg", ".netrc", ".config/gh", ".config/gcloud", ".kube", ".docker", ".codex", ".claude",
                             ".claude.json", "Library/Keychains", "Library/Cookies", "Library/Messages", "Library/Mail", "Library/Safari",
                             "Library/Application Support/Google/Chrome", "Library/Application Support/Firefox",
                             "Library/Application Support/BraveSoftware", "Library/Application Support/Arc"]) + [Policy.resolve(Config.home.path)]
        // Later rules win, so the denials at the end hold even if a project folder contains these paths.
        return """
        (version 1)
        (allow default)
        (deny network*)
        (deny appleevent-send)
        (deny lsopen)
        (deny job-creation)
        (deny user-preference-write)
        (deny mach-lookup (global-name "com.apple.pasteboard.1") (global-name "com.apple.cfprefsd.agent") (global-name "com.apple.cfprefsd.daemon"))
        (deny signal)
        (allow signal (target same-sandbox))
        (deny process-exec (literal "/bin/launchctl") (literal "/usr/bin/osascript") (literal "/usr/bin/open") (literal "/usr/bin/security") (literal "/usr/bin/shortcuts"))
        (deny file-write*)
        (allow file-write* \(paths(writable)) (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty"))
        (deny file-read* file-write* \(paths(secret)))
        (deny file-write* \(paths([app])))
        """
    }

    func wrap(_ argv: [String]) -> [String] { ["/usr/bin/sandbox-exec", "-p", profile] + argv }
}
