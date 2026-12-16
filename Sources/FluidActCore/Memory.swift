import Foundation

/// Short notes the assistant keeps between conversations, so familiar tasks take fewer steps: facts the user told it,
/// and routes that worked. Kept in ~/.fluidact/memory.md, one note per line, which the user can read, edit and clear
/// in Settings. Commands can't write there, because the sandbox protects FluidAct's folder.
public enum Memory {
    public static var url: URL { Config.home.appendingPathComponent("memory.md") }
    /// Older notes are dropped beyond this, so the instructions stay short.
    static let maxNotes = 60
    static let maxNoteLength = 240

    /// The notes, oldest first.
    public static func notes() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return lines(text)
    }

    /// Splits text into notes: one per line, without list markers or blank lines.
    static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { clean(String($0)) }
    }

    /// One line, plain spacing, limited length. Nil if nothing is left.
    static func clean(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "• "] where s.hasPrefix(marker) { s = String(s.dropFirst(marker.count)) }
        s = s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        s = String(s.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format })
        guard !s.isEmpty else { return nil }
        return s.count > maxNoteLength ? String(s.prefix(maxNoteLength - 1)) + "…" : s
    }

    /// Saves a note. A note that repeats an earlier one replaces it, so it moves to the end. Returns the note as saved.
    @discardableResult
    public static func remember(_ note: String) throws -> String {
        guard let note = clean(note) else { throw FluidActError("The note is empty") }
        if let secret = Policy.secretNames.first(where: note.lowercased().contains) {
            throw FluidActError("Not saved: notes must not hold secrets, and this one mentions “\(secret)”")
        }
        var all = notes().filter { $0.lowercased() != note.lowercased() }
        all.append(note)
        try write(Array(all.suffix(maxNotes)))
        return note
    }

    /// Removes the notes that contain this text, ignoring case. Returns how many were removed.
    @discardableResult
    public static func forget(_ text: String) throws -> Int {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { throw FluidActError("Say which note to forget") }
        let all = notes(), kept = all.filter { !$0.lowercased().contains(wanted) }
        if kept.count != all.count { try write(kept) }
        return all.count - kept.count
    }

    /// Replaces the notes with the user's own edit from Settings.
    public static func save(_ text: String) throws { try write(Array(lines(text).suffix(maxNotes))) }

    public static func clear() throws { try write([]) }

    private static func write(_ notes: [String]) throws {
        try FileManager.default.createDirectory(at: Config.home, withIntermediateDirectories: true)
        let text = notes.map { "- " + $0 }.joined(separator: "\n") + (notes.isEmpty ? "" : "\n")
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// The notes as they go into the assistant's instructions, or nil when there are none.
    static func forPrompt() -> String? {
        let all = notes()
        guard !all.isEmpty else { return nil }
        return all.map { "- " + $0 }.joined(separator: "\n")
    }
}
