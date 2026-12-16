import Foundation

/// Requests simple enough to do at once, with no model: "scroll down", "next tab", "open Safari", "type hello".
/// Each step is an ordinary tool call, so it goes through the same safety checks and approvals as the model's.
/// Anything not matched exactly goes to the model, so this only ever saves time.
public struct Instant: Equatable {
    public struct Step: Equatable {
        public let tool: String
        public let args: [String: String]
        public init(_ tool: String, _ args: [String: String]) { self.tool = tool; self.args = args }
        public var json: JSON {
            var out: JSON = [:]
            for (k, v) in args { out[k] = k == "amount" ? (Int(v) ?? 10) as Any : v }
            return out
        }
    }
    public let steps: [Step]

    /// Browsers, where back, forward, reload and the tab shortcuts mean what people expect.
    public static let browsers: Set<String> = [
        "com.apple.safari", "com.google.chrome", "com.google.chrome.canary", "org.mozilla.firefox",
        "company.thebrowser.browser", "com.microsoft.edgemac", "com.brave.browser", "com.operasoftware.opera",
        "com.vivaldi.vivaldi", "app.zen-browser.zen", "org.chromium.chromium", "com.kagi.kagimacos",
    ]

    /// The request as a command, or nil when the model should handle it.
    /// `last` is the previous instant command, for "again" and "more".
    /// `app` is the front app's bundle ID. `isApp` says whether a name is exactly an installed app's.
    public static func parse(_ request: String, name: String, app: String?, last: Instant?, isApp: (String) -> Bool) -> Instant? {
        var text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        // Words typed in quotes keep their case and punctuation; everything else is matched loosely.
        if let typed = typing(text, name: name) { return Instant(steps: [Step("type_text", ["text": typed])]) }
        text = normalise(text, name: name)
        guard !text.isEmpty else { return nil }

        if ["again", "do it again", "do that again", "once more", "more", "a little more", "a bit more", "keep going", "repeat", "repeat that"].contains(text) {
            return last
        }

        let words = text.split(separator: " ").map(String.init)
        let browser = app.map { browsers.contains($0.lowercased()) } ?? false

        // Scrolling: "scroll down", "scroll down a lot", "scroll up a little", "page down".
        if let first = words.first, first == "scroll" || text.hasPrefix("page ") {
            let rest = Array(words.dropFirst())
            guard let direction = rest.first, ["up", "down", "left", "right"].contains(direction) else { return nil }
            let tail = rest.dropFirst().joined(separator: " ")
            let amounts = ["": 10, "a lot": 30, "a little": 3, "a bit": 3, "slightly": 3, "more": 10, "lots": 30]
            guard let amount = amounts[tail] else { return nil }
            return Instant(steps: [Step("scroll", ["direction": direction, "amount": String(first == "page" ? 25 : amount)])])
        }

        // Fixed phrases, each one key press.
        let everywhere: [String: String] = [
            "undo": "cmd+z", "undo that": "cmd+z", "redo": "cmd+shift+z",
            "copy": "cmd+c", "copy that": "cmd+c", "paste": "cmd+v", "paste it": "cmd+v", "cut": "cmd+x",
            "select all": "cmd+a", "zoom in": "cmd+=", "zoom out": "cmd+-", "actual size": "cmd+0", "reset zoom": "cmd+0",
            "save": "cmd+s", "save it": "cmd+s", "escape": "escape", "press escape": "escape",
            "next window": "cmd+`", "switch window": "cmd+`",
            "go to top": "cmd+up", "scroll to top": "cmd+up", "go to the top": "cmd+up", "scroll to the top": "cmd+up",
            "go to bottom": "cmd+down", "scroll to bottom": "cmd+down", "go to the bottom": "cmd+down", "scroll to the bottom": "cmd+down",
        ]
        let inBrowser: [String: String] = [
            "next tab": "ctrl+tab", "previous tab": "ctrl+shift+tab", "last tab": "ctrl+shift+tab",
            "new tab": "cmd+t", "open a new tab": "cmd+t", "open new tab": "cmd+t", "close tab": "cmd+w", "close this tab": "cmd+w",
            "close the tab": "cmd+w", "reopen tab": "cmd+shift+t", "reopen closed tab": "cmd+shift+t", "reopen the tab": "cmd+shift+t",
            "go back": "cmd+[", "back": "cmd+[", "go forward": "cmd+]", "forward": "cmd+]",
            "reload": "cmd+r", "refresh": "cmd+r", "reload the page": "cmd+r", "refresh the page": "cmd+r", "reload page": "cmd+r", "refresh page": "cmd+r",
            "find": "cmd+f", "find on page": "cmd+f", "find in page": "cmd+f", "address bar": "cmd+l", "go to address bar": "cmd+l",
        ]
        if let key = everywhere[text] ?? (browser ? inBrowser[text] : nil) {
            return Instant(steps: [Step("press_key", ["key": key])])
        }

        // "press cmd t", "press command shift t", "hit return".
        if let first = words.first, ["press", "hit"].contains(first), words.count > 1 {
            let key = keyCombo(Array(words.dropFirst()))
            guard let key, (try? Mac.parse(key)) != nil else { return nil }
            return Instant(steps: [Step("press_key", ["key": key])])
        }

        // "open Safari", "launch Notes", "switch to Mail". Only an exact app name, so "open my last email" goes to the model.
        if let first = words.first, ["open", "launch", "start"].contains(first) || text.hasPrefix("switch to ") || text.hasPrefix("go to ") {
            let skip = text.hasPrefix("switch to ") || text.hasPrefix("go to ") ? 2 : 1
            var app = words.dropFirst(skip)
            if app.first == "the" { app = app.dropFirst() }
            if app.last == "app" { app = app.dropLast() }
            let appName = app.joined(separator: " ")
            guard !appName.isEmpty, isApp(appName) else { return nil }
            return Instant(steps: [Step("open_app", ["name": appName])])
        }
        return nil
    }

    /// "type hello world" types the words as spoken, with the original case.
    static func typing(_ request: String, name: String) -> String? {
        var text = stripName(request, name: name)
        for p in ["type ", "Type "] where text.hasPrefix(p) {
            text = String(text.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            // Speech recognition adds a full stop at the end; that wasn't part of what to type.
            if text.hasSuffix("."), !text.hasSuffix("..") { text.removeLast() }
            if text.count >= 2, let f = text.first, let l = text.last, "\"“'‘".contains(f), "\"”'’".contains(l) {
                text = String(text.dropFirst().dropLast())
            }
            // "type in the search box hello" needs the model to find the box.
            let lower = text.lowercased()
            if text.isEmpty || ["in ", "into ", "on ", "a ", "an ", "the ", "my ", "this ", "that ", "it "].contains(where: lower.hasPrefix) { return nil }
            return text
        }
        return nil
    }

    static func stripName(_ request: String, name: String) -> String {
        var text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerName = name.lowercased()
        for greeting in ["hey ", "ok ", "okay ", ""] {
            let prefix = greeting + lowerName
            if !lowerName.isEmpty, text.lowercased().hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!:"))
                break
            }
        }
        return text
    }

    static func normalise(_ request: String, name: String) -> String {
        var text = stripName(request, name: name).lowercased()
        text = text.replacingOccurrences(of: "’", with: "'")
        text = String(text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "'" ? Character($0) : " " })
        var words = text.split(separator: " ").map(String.init)
        for polite in ["please", "can you", "could you", "would you", "just"] {
            let parts = polite.split(separator: " ").map(String.init)
            if words.starts(with: parts) { words.removeFirst(parts.count) }
        }
        if words.last == "please" { words.removeLast() }
        if words.suffix(2) == ["for", "me"] { words.removeLast(2) }
        return words.joined(separator: " ")
    }

    /// Spoken keys as a combo: ["command", "shift", "t"] → "cmd+shift+t".
    static func keyCombo(_ words: [String]) -> String? {
        let names = ["command": "cmd", "cmd": "cmd", "shift": "shift", "option": "option", "alt": "option",
                     "control": "ctrl", "ctrl": "ctrl", "enter": "return", "return": "return", "escape": "escape", "esc": "escape",
                     "tab": "tab", "space": "space", "delete": "delete", "backspace": "delete",
                     "up": "up", "down": "down", "left": "left", "right": "right", "home": "home", "end": "end"]
        var parts: [String] = []
        for w in words where w != "and" && w != "plus" && w != "the" && w != "key" {
            if let n = names[w] { parts.append(n) } else if w.count == 1 { parts.append(w) } else { return nil }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "+")
    }
}
