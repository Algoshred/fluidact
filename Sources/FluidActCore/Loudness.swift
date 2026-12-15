import Foundation

/// Turns microphone levels into 0 (only the room) to 1 (speaking up), so a picture of the sound stays still until somebody talks.
public struct LoudnessMeter {
    private var floor = -50.0   // how loud the room is, in decibels
    public init() {}

    public mutating func feed(level: Float, seconds: Double) -> Double {
        let db = 20 * log10(Double(max(level, 0.00001)))
        // Follow the room: at once when it gets quieter, slowly when it gets louder, and never as far as a voice.
        floor = db < floor ? max(db, -65) : min(db, floor + 1.5 * seconds, -32)
        return min(1, max(0, (db - floor - 8) / 22))
    }
}
