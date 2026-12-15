import XCTest
@testable import FluidActCore

final class AppDataTests: XCTestCase {
    func testDates() throws {
        let c = Calendar.current
        let t = try XCTUnwrap(AppData.date("2026-12-16T13:05"))
        XCTAssertFalse(t.allDay)
        XCTAssertEqual(c.dateComponents([.year, .month, .day, .hour, .minute], from: t.date), DateComponents(year: 2026, month: 12, day: 16, hour: 13, minute: 5))
        XCTAssertEqual(AppData.date("2026-12-16T13:05:30").map { c.component(.second, from: $0.date) }, 30)
        XCTAssertEqual(AppData.date(" 2026-12-16 ")?.allDay, true)
        XCTAssertEqual(AppData.date("2026-12-16T13:05:00Z")?.date, Date(timeIntervalSince1970: 1797426300))
        for bad in ["tomorrow", "16/12/2026", "", "2026-13-40T99:99"] { XCTAssertNil(AppData.date(bad), bad) }
        XCTAssertTrue(AppData.show(t.date).hasSuffix("2026-12-16 13:05"))
    }

    func testNoteTextCannotBecomeMarkup() {
        let html = AppData.noteHTML(title: "<script>x</script> & co", body: "line 1\n\n<b>line 3</b>")
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("<b>"))
        XCTAssertTrue(html.contains("&lt;script&gt;x&lt;/script&gt; &amp; co"))
        XCTAssertEqual(html.components(separatedBy: "<div>").count - 1, 4)   // the title and three lines
        // Text reaches the scripts only as arguments, never in their source.
        XCTAssertTrue(AppData.addNoteScript.contains("item 1 of argv"))
        XCTAssertTrue(AppData.findNotesScript.contains("item 1 of argv"))
    }

    func testMenuTitles() {
        let titles = ["New Note", "New Folder", "Save As…", "Close", "Close All"]
        XCTAssertEqual(Mac.pick("new note", from: titles), 0)
        XCTAssertEqual(Mac.pick("Save As...", from: titles), 2)
        XCTAssertEqual(Mac.pick("save", from: titles), 2)
        XCTAssertEqual(Mac.pick("Close", from: titles), 3)       // exact beats a longer one
        XCTAssertNil(Mac.pick("New", from: titles))              // two start with it
        XCTAssertNil(Mac.pick("Delete", from: titles))
    }

    func testMenuAndAddingNeedApprovalOutsideYolo() {
        let normal = Policy(config: Config())
        var yolo = normal; yolo.yolo = true
        func asks(_ v: Verdict) -> Bool { if case .ask = v { return true }; if case .askClick = v { return true }; return false }
        func unasked(_ v: Verdict) -> Bool { if case .allowUnasked = v { return true }; return false }
        XCTAssertTrue(asks(normal.add("Add x")))
        XCTAssertTrue(unasked(yolo.add("Add x")))
        XCTAssertEqual(normal.menu("New Note", app: "Notes"), .allow)
        for t in ["Quit Notes", "Close Window"] { XCTAssertTrue(asks(normal.menu(t, app: "A")), t); XCTAssertTrue(unasked(yolo.menu(t, app: "A")), t) }
        for t in ["Delete Note", "Send Message", "Empty Trash", "Share…"] { XCTAssertTrue(asks(normal.menu(t, app: "A")), t); XCTAssertTrue(asks(yolo.menu(t, app: "A")), t) }
    }

    func testBlockedAppsAndPreviewMode() async {
        let a = FakeAppDataApprover()
        var config = Config()
        config.blockedApps = ["com.apple.notes", "com.apple.iCal"]
        let t = Tools(config: config, approver: a)
        for (tool, args) in [("find_notes", ["text": "x"]), ("add_note", ["title": "x", "body": "y"]), ("calendar_events", ["from": "2026-12-16", "to": "2026-12-17"])] as [(String, JSON)] {
            let r = await t.call(tool, args, epoch: t.currentEpoch)
            XCTAssertTrue(r.isError, tool)
            XCTAssertTrue(r.plainText.contains("blocked"), r.plainText)
        }
        t.previewOnly = true
        let r = await t.call("add_reminder", ["title": "Buy milk"], epoch: t.currentEpoch)
        XCTAssertTrue(r.plainText.contains("Preview mode"))
        XCTAssertTrue(a.requests.isEmpty)
    }

    func testToolNamesAreUnique() {
        let names = Tools.definitions.compactMap { $0["name"] as? String }
        XCTAssertEqual(names.count, Set(names).count)
        for n in ["choose_menu", "calendar_events", "add_calendar_event", "reminders", "add_reminder", "find_contact", "add_note", "find_notes"] {
            XCTAssertTrue(names.contains(n), n)
        }
    }
}

private final class FakeAppDataApprover: Approver {
    var requests: [ApprovalRequest] = []
    func approve(_ request: ApprovalRequest) async -> Decision { requests.append(request); return .deny }
    func cancelPending() {}
}

final class WakePauseTests: XCTestCase {
    func testWhenToStopListening() throws {
        var c = Config()
        XCTAssertEqual(c.wakeAwayMinutes, 5); XCTAssertTrue(c.wakePausesForCalls); XCTAssertFalse(c.wakePausesOnBattery)
        XCTAssertNil(WakePause.reason(idle: 299, micUsers: [], onBattery: true, config: c))
        XCTAssertEqual(WakePause.reason(idle: 300, micUsers: [], onBattery: false, config: c), .away)
        XCTAssertEqual(WakePause.reason(idle: 0, micUsers: ["zoom.us"], onBattery: false, config: c), .microphone("zoom.us"))
        c.wakeAwayMinutes = 0; c.wakePausesForCalls = false
        XCTAssertNil(WakePause.reason(idle: 99999, micUsers: ["zoom.us"], onBattery: true, config: c))
        c.wakePausesOnBattery = true
        XCTAssertEqual(WakePause.reason(idle: 0, micUsers: [], onBattery: true, config: c), .battery)
        c.wakeAwayMinutes = 15
        XCTAssertNil(WakePause.reason(idle: 899, micUsers: [], onBattery: false, config: c))
        // Older settings files have none of these; a negative number means never.
        let old = try JSONDecoder().decode(Config.self, from: Data(#"{"wakeWord": true, "wakeAwayMinutes": -3}"#.utf8))
        XCTAssertEqual(old.wakeAwayMinutes, 0); XCTAssertTrue(old.wakePausesForCalls)
    }
}
