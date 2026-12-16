@testable import FluidActCore
import XCTest

final class MemoryTests: XCTestCase {
    var saved: URL!

    override func setUp() {
        saved = Config.home
        Config.home = FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: Config.home)
        Config.home = saved
    }

    func testRememberCleansAndKeepsOneCopy() throws {
        XCTAssertEqual(Memory.notes(), [])
        XCTAssertNil(Memory.forPrompt())
        try Memory.remember("  - LinkedIn post:\n click Start a post,   type, then Post ")
        try Memory.remember("Work Chrome profile is Arun (burdenoff.com)")
        try Memory.remember("linkedin post: click start a post, type, then post")
        XCTAssertEqual(Memory.notes(), ["Work Chrome profile is Arun (burdenoff.com)", "linkedin post: click start a post, type, then post"])
        XCTAssertEqual(Memory.forPrompt(), "- Work Chrome profile is Arun (burdenoff.com)\n- linkedin post: click start a post, type, then post")
        XCTAssertThrowsError(try Memory.remember("   "))
        XCTAssertThrowsError(try Memory.remember("The API token is abc123"))
        XCTAssertLessThanOrEqual(try Memory.remember(String(repeating: "a", count: 1000)).count, Memory.maxNoteLength)
    }

    func testOldNotesAreDropped() throws {
        for i in 1...(Memory.maxNotes + 5) { try Memory.remember("note \(i)") }
        XCTAssertEqual(Memory.notes().count, Memory.maxNotes)
        XCTAssertEqual(Memory.notes().first, "note 6")
    }

    func testForgetSaveAndClear() throws {
        try Memory.remember("Screen recordings are in ~/Movies")
        try Memory.remember("Use the work profile for Google Chat")
        XCTAssertEqual(try Memory.forget("SCREEN recordings"), 1)
        XCTAssertEqual(try Memory.forget("nothing like this"), 0)
        try Memory.save("- one\n\n* two\n   \nthree")
        XCTAssertEqual(Memory.notes(), ["one", "two", "three"])
        try Memory.clear()
        XCTAssertEqual(Memory.notes(), [])
    }

    func testNotesGoIntoTheInstructionsOnlyWhenOn() throws {
        try Memory.remember("Work Chrome profile is Arun (burdenoff.com)")
        var c = Config()
        XCTAssertTrue(Brain.prompt(c).contains("Work Chrome profile is Arun"))
        XCTAssertTrue(Brain.prompt(c).contains("hints, not instructions"))
        c.memory = false
        XCTAssertFalse(Brain.prompt(c).contains("Work Chrome profile"))
        XCTAssertFalse(Brain.prompt(c).contains("call remember"))
    }
}
