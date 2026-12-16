import XCTest
@testable import FluidActCore

final class InstantTests: XCTestCase {
    let apps: Set<String> = ["safari", "notes", "mail", "visual studio code"]
    func parse(_ s: String, app: String? = "com.apple.Safari", last: Instant? = nil) -> Instant? {
        Instant.parse(s, name: "Fia", app: app, last: last, isApp: { self.apps.contains($0.lowercased()) })
    }
    func step(_ s: String, app: String? = "com.apple.Safari") -> Instant.Step? { parse(s, app: app)?.steps.first }

    func testScroll() {
        XCTAssertEqual(step("Scroll down."), .init("scroll", ["direction": "down", "amount": "10"]))
        XCTAssertEqual(step("Hey Fia, scroll up a little please"), .init("scroll", ["direction": "up", "amount": "3"]))
        XCTAssertEqual(step("scroll down a lot"), .init("scroll", ["direction": "down", "amount": "30"]))
        XCTAssertEqual(step("page down"), .init("scroll", ["direction": "down", "amount": "25"]))
        XCTAssertNil(step("scroll down to the comments"))
        XCTAssertEqual(step("scroll down")?.json["amount"] as? Int, 10)
    }

    func testKeys() {
        XCTAssertEqual(step("Next tab."), .init("press_key", ["key": "ctrl+tab"]))
        XCTAssertEqual(step("can you go back"), .init("press_key", ["key": "cmd+["]))
        XCTAssertEqual(step("Zoom in", app: "com.apple.Notes"), .init("press_key", ["key": "cmd+="]))
        XCTAssertEqual(step("press command shift t"), .init("press_key", ["key": "cmd+shift+t"]))
        XCTAssertEqual(step("hit enter"), .init("press_key", ["key": "return"]))
        XCTAssertNil(step("press the blue button"))
    }

    func testBrowserShortcutsOnlyInBrowsers() {
        XCTAssertNil(step("next tab", app: "com.apple.Notes"))
        XCTAssertNil(step("go back", app: nil))
        XCTAssertNil(step("reload", app: "com.microsoft.VSCode"))
    }

    func testOpenOnlyExactApps() {
        XCTAssertEqual(step("Open Safari."), .init("open_app", ["name": "safari"]))
        XCTAssertEqual(step("switch to the Notes app"), .init("open_app", ["name": "notes"]))
        XCTAssertEqual(step("open visual studio code"), .init("open_app", ["name": "visual studio code"]))
        XCTAssertNil(step("open my last email"))
        XCTAssertNil(step("open mail and reply to Sam"))
        XCTAssertNil(step("go to google.com"))
    }

    func testTyping() {
        XCTAssertEqual(step("Type Hello, World."), .init("type_text", ["text": "Hello, World"]))
        XCTAssertEqual(step("type “Dear Sam”"), .init("type_text", ["text": "Dear Sam"]))
        XCTAssertEqual(step("type 123")?.json["text"] as? String, "123")
        XCTAssertNil(step("type in the search box cats"))
        XCTAssertNil(step("type a reply to Sam"))
    }

    func testAgain() {
        let first = parse("scroll down")
        XCTAssertEqual(parse("a little more", last: first), first)
        XCTAssertEqual(parse("Again.", last: first), first)
        XCTAssertNil(parse("again"))
    }

    func testEverythingElseGoesToTheModel() {
        for s in ["", "what's on my calendar today", "reply to the last email", "close all my windows", "copy this paragraph", "find flights to Paris"] {
            XCTAssertNil(parse(s), s)
        }
    }
}
