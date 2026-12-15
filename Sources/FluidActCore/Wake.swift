import Foundation

private func wakeWords(_ text: String) -> [(word: String, end: String.Index)] {
    var out: [(String, String.Index)] = []
    var i = text.startIndex
    while i < text.endIndex {
        guard text[i].isLetter || text[i].isNumber else { i = text.index(after: i); continue }
        var j = i
        while j < text.endIndex, text[j].isLetter || text[j].isNumber || "'’".contains(text[j]) { j = text.index(after: j) }
        out.append((text[i..<j].lowercased().replacingOccurrences(of: "’", with: "'"), j))
        i = j
    }
    return out
}

private func distance(_ a: String, _ b: String) -> Int {
    let b = Array(b)
    var row = Array(0...b.count)
    for (i, x) in a.enumerated() {
        var corner = row[0]
        row[0] = i + 1
        for j in b.indices {
            let next = min(row[j + 1] + 1, row[j] + 1, corner + (x == b[j] ? 0 : 1))
            corner = row[j + 1]; row[j + 1] = next
        }
    }
    return row[b.count]
}

/// Long names may be heard slightly wrong. For short ones that would match ordinary words.
private func sounds(_ heard: String, like word: String) -> Bool {
    heard == word || distance(heard, word) <= (word.count >= 7 ? 2 : word.count == 6 ? 1 : 0)
}

/// If `text` contains "hey <name>", or a phrase learned from the user's voice, returns whatever was said after it.
/// The name alone never counts, so talking about the assistant doesn't wake it.
public func wakeRemainder(_ text: String, name: String, learned: [String] = []) -> String? {
    let words = wakeWords(text), name = wakeWords(name).map(\.word)
    guard !name.isEmpty else { return nil }
    // "Hey" is often heard as "play". Only accept that before a distinctive name.
    let openers = ["hey", "hi", "ok", "okay"] + (name.contains { $0.count >= 6 } ? ["play"] : [])
    let phrases = openers.map { [$0] + name } + learned.map { wakeWords($0).map(\.word) }.filter { $0.count > 1 }
    for start in words.indices {
        for phrase in phrases where start + phrase.count <= words.count {
            let heard = words[start..<start + phrase.count].map(\.word)
            let matches = zip(heard, phrase).allSatisfy { sounds($0, like: $1) }
            if matches {
                return String(text[words[start + phrase.count - 1].end...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            }
        }
    }
    return nil
}

/// What recognition heard when the user said the wake phrase, if it is distinctive enough to listen for.
public func learnablePhrase(_ heard: String) -> String? {
    let words = wakeWords(heard).map(\.word)
    let common: Set<String> = ["hey", "hi", "ok", "okay", "a", "i", "the", "my", "play", "say", "open", "yeah", "yes", "no", "go", "to", "you",
                               "is", "it", "and", "he", "she", "what", "there", "that", "this", "girl", "guys", "man", "i'll", "i'm", "how", "are",
                               "for", "from", "here", "her", "him", "his", "they", "them", "we", "was", "were", "with", "now", "well", "just", "let",
                               "get", "can", "did", "will", "would", "all", "but", "not", "have", "has", "had", "see", "very", "good", "sir"]
    guard (2...4).contains(words.count), !words.contains("siri"),
          words.contains(where: { $0.count >= 3 && !common.contains($0) }) else { return nil }
    return words.joined(separator: " ")
}

/// Decides from several tries, each a list of guesses with the best first, which extra phrases to listen for.
/// Returns nil if fewer than two tries were usable.
public func learnWake(_ tries: [[String]], name: String) -> [String]? {
    var usable = 0, best: Set<String> = [], seen: [String: Int] = [:]
    for guesses in tries {
        let phrases = guesses.filter { wakeRemainder($0, name: name) == nil }.map(learnablePhrase)
        for p in Set(phrases.compactMap { $0 }) { seen[p, default: 0] += 1 }
        if guesses.contains(where: { wakeRemainder($0, name: name) != nil }) { usable += 1 }
        else if let p = phrases.compactMap({ $0 }).first { usable += 1; best.insert(p) }
    }
    guard usable >= 2 else { return nil }
    // A second-choice guess must turn up in more than one try.
    return best.union(seen.filter { $0.value > 1 }.keys).sorted()
}

/// Finds stretches of speech by loudness, so recognition only runs when somebody is talking.
/// Time is counted in audio, not on the clock.
public struct SpeechGate {
    public enum Event: Equatable { case none, began, ended }
    public private(set) var speaking = false
    /// Seconds since the last loud moment.
    public private(set) var quiet = 0.0
    private var length = 0.0
    private var floor: Float = 0.002
    private let longest = 15.0

    public init() {}

    /// `patience` is how long a pause ends the stretch.
    public mutating func feed(level: Float, seconds: Double, patience: Double) -> Event {
        let loud = level > max(0.004, floor * 3)
        // Follow the room: drop quickly when it gets quieter, rise slowly when it gets louder.
        floor += (level - floor) * (level < floor ? 0.2 : speaking ? 0.002 : 0.02)
        quiet = loud ? 0 : quiet + seconds
        guard speaking else {
            guard loud else { return .none }
            speaking = true; length = 0
            return .began
        }
        length += seconds
        guard quiet > patience || length > longest else { return .none }
        speaking = false
        return .ended
    }
}
