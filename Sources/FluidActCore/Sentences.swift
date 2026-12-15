import Foundation

private func nameWords(_ name: String) -> [String] { name.lowercased().split { !$0.isLetter }.map(String.init) }

/// Reads a spoken answer to an approval: true, false, or nil when it isn't clearly either.
/// Any negative word means no. Approval needs the whole answer to be a known phrase, and "yes" alone isn't one.
public func approvalAnswer(_ text: String, name: String = Config.defaultName) -> Bool? {
    let words = text.lowercased().replacingOccurrences(of: "’", with: "'")
        .split { !$0.isLetter && $0 != "'" }.map(String.init)
    let negative: Set<String> = ["no", "not", "don't", "dont", "never", "deny", "denied", "decline", "declined", "reject",
                                 "rejected", "cancel", "stop", "wait", "nope"]
    if words.contains(where: negative.contains) { return false }
    let phrase = words.filter { !(["hey", "ok", "okay", "yes", "please"] + nameWords(name)).contains($0) }.joined(separator: " ")
    return ["approve", "approved", "i approve", "approve it", "approve this", "confirm", "confirmed", "i confirm", "confirm it",
            "i confirm it"].contains(phrase) ? true : nil
}

/// Whether a spoken request only asks to end the conversation. "Stop the music" is a normal request.
public func endsConversation(_ text: String, name: String = Config.defaultName) -> Bool {
    let words = text.lowercased().split { !$0.isLetter && $0 != "'" && $0 != "’" }.map(String.init)
        .filter { !(["hey", "ok", "okay", "please", "now", "thanks"] + nameWords(name)).contains($0) }
    return ["stop listening", "stop", "goodbye", "bye", "that's all", "that’s all", "thats all", "end conversation", "thank you"]
        .contains(words.joined(separator: " "))
}

/// Removes and returns the complete sentences at the start of `buffer`, so speech can begin before the reply ends.
public func takeSentences(_ buffer: inout String) -> String {
    var end: String.Index?
    var i = buffer.startIndex
    while i < buffer.endIndex {
        let next = buffer.index(after: i)
        if buffer[i].isNewline { end = next }
        else if ".!?".contains(buffer[i]), next < buffer.endIndex, buffer[next].isWhitespace { end = next }
        i = next
    }
    guard let end else { return "" }
    defer { buffer = String(buffer[end...]) }
    return buffer[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
}
