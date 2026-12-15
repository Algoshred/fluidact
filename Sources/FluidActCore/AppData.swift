import Contacts
import EventKit
import Foundation

/// Calendar, Reminders, Contacts and Notes, used directly instead of through their windows: one step instead of many.
/// It can read and add. It never changes or deletes anything that is already there.
final class AppData {
    private let events = EKEventStore()

    static let apps = ["calendar": "com.apple.iCal", "reminders": "com.apple.reminders", "contacts": "com.apple.AddressBook", "notes": "com.apple.Notes"]

    // MARK: Dates

    /// Local times as the planner writes them: 2026-12-16T13:00, with or without seconds or a time zone, or just a date.
    static func date(_ s: String) -> (date: Date, allDay: Bool)? {
        let s = s.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = options
            if let d = iso.date(from: s) { return (d, false) }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        for (format, allDay) in [("yyyy-MM-dd'T'HH:mm:ss", false), ("yyyy-MM-dd'T'HH:mm", false), ("yyyy-MM-dd HH:mm", false), ("yyyy-MM-dd", true)] {
            f.dateFormat = format
            if let d = f.date(from: s) { return (d, allDay) }
        }
        return nil
    }

    static func show(_ d: Date, allDay: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        f.dateFormat = allDay ? "EEE yyyy-MM-dd" : "EEE yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    // MARK: Calendar

    private func calendarAccess() async throws {
        guard try await events.requestFullAccessToEvents() else {
            throw FluidActError("FluidAct can't use Calendar. Ask the user to allow it in System Settings > Privacy & Security > Calendars.")
        }
    }

    func listEvents(from: Date, to: Date, search: String?) async throws -> String {
        try await calendarAccess()
        guard to > from, to.timeIntervalSince(from) <= 400 * 86400 else { throw FluidActError("Give a range of up to 400 days, with the end after the start") }
        var found = events.events(matching: events.predicateForEvents(withStart: from, end: to, calendars: nil))
        if let q = search?.lowercased(), !q.isEmpty {
            found = found.filter { [$0.title, $0.location, $0.notes].compactMap { $0?.lowercased() }.contains { $0.contains(q) } }
        }
        found.sort { $0.startDate < $1.startDate }
        if found.isEmpty { return "No events between \(AppData.show(from)) and \(AppData.show(to))." }
        let lines = found.prefix(60).map { e -> String in
            var line = "\(AppData.show(e.startDate, allDay: e.isAllDay))" + (e.isAllDay ? " (all day)" : "–\(AppData.show(e.endDate).suffix(5))")
            line += "  \(e.title ?? "Untitled")  [\(e.calendar.title)]"
            if let place = e.location, !place.isEmpty { line += "  at \(place)" }
            return line
        }
        return lines.joined(separator: "\n") + (found.count > 60 ? "\n…and \(found.count - 60) more. Narrow the range." : "")
    }

    func addEvent(title: String, start: String, end: String?, location: String?, notes: String?, calendar: String?) async throws -> String {
        try await calendarAccess()
        guard let s = AppData.date(start) else { throw FluidActError("Couldn't read the start time “\(start)”. Use a form like 2026-12-16T13:00.") }
        let e = EKEvent(eventStore: events)
        e.title = title
        e.isAllDay = s.allDay
        e.startDate = s.date
        if let end, let f = AppData.date(end) { e.endDate = f.date } else { e.endDate = s.allDay ? s.date : s.date.addingTimeInterval(3600) }
        guard e.endDate >= e.startDate else { throw FluidActError("The end is before the start") }
        e.location = location; e.notes = notes
        e.calendar = try writable(calendar, among: events.calendars(for: .event), default: events.defaultCalendarForNewEvents)
        try events.save(e, span: .thisEvent, commit: true)
        return "Added “\(title)” to \(e.calendar.title) on \(AppData.show(e.startDate, allDay: e.isAllDay))" + (e.isAllDay ? "" : " to \(AppData.show(e.endDate).suffix(5))")
    }

    private func writable(_ name: String?, among all: [EKCalendar], default fallback: EKCalendar?) throws -> EKCalendar {
        let usable = all.filter(\.allowsContentModifications)
        if let name, !name.isEmpty {
            guard let c = usable.first(where: { $0.title.lowercased() == name.lowercased() }) else {
                throw FluidActError("No calendar or list called “\(name)”. There are: \(usable.map(\.title).joined(separator: ", "))")
            }
            return c
        }
        guard let c = fallback ?? usable.first else { throw FluidActError("There is no calendar or list to add to") }
        return c
    }

    // MARK: Reminders

    private func remindersAccess() async throws {
        guard try await events.requestFullAccessToReminders() else {
            throw FluidActError("FluidAct can't use Reminders. Ask the user to allow it in System Settings > Privacy & Security > Reminders.")
        }
    }

    func listReminders(list: String?, done: Bool) async throws -> String {
        try await remindersAccess()
        var lists = events.calendars(for: .reminder)
        if let list, !list.isEmpty {
            lists = lists.filter { $0.title.lowercased() == list.lowercased() }
            if lists.isEmpty { throw FluidActError("No list called “\(list)”. There are: \(events.calendars(for: .reminder).map(\.title).joined(separator: ", "))") }
        }
        let predicate = done ? events.predicateForCompletedReminders(withCompletionDateStarting: Date().addingTimeInterval(-30 * 86400), ending: nil, calendars: lists)
                             : events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
        let found: [EKReminder] = await withCheckedContinuation { c in events.fetchReminders(matching: predicate) { c.resume(returning: $0 ?? []) } }
        if found.isEmpty { return done ? "No reminders completed in the last 30 days." : "No open reminders." }
        let cal = Calendar.current
        let lines = found.prefix(80).map { r -> String in
            var line = "\(r.isCompleted ? "✓" : "○") \(r.title ?? "Untitled")  [\(r.calendar.title)]"
            if let due = r.dueDateComponents, let d = cal.date(from: due) { line += "  due \(AppData.show(d, allDay: due.hour == nil))" }
            return line
        }
        return lines.joined(separator: "\n") + (found.count > 80 ? "\n…and \(found.count - 80) more." : "")
    }

    func addReminder(title: String, due: String?, list: String?, notes: String?) async throws -> String {
        try await remindersAccess()
        let r = EKReminder(eventStore: events)
        r.title = title; r.notes = notes
        r.calendar = try writable(list, among: events.calendars(for: .reminder), default: events.defaultCalendarForNewReminders())
        if let due, !due.isEmpty {
            guard let d = AppData.date(due) else { throw FluidActError("Couldn't read the due time “\(due)”. Use a form like 2026-12-16T09:00.") }
            let parts: Set<Calendar.Component> = d.allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
            r.dueDateComponents = Calendar.current.dateComponents(parts, from: d.date)
            if !d.allDay { r.addAlarm(EKAlarm(absoluteDate: d.date)) }
        }
        try events.save(r, commit: true)
        return "Added the reminder “\(title)” to \(r.calendar.title)" + (due.flatMap(AppData.date).map { ", due \(AppData.show($0.date, allDay: $0.allDay))" } ?? "")
    }

    // MARK: Contacts

    func findContacts(_ name: String) async throws -> String {
        let store = CNContactStore()
        guard try await store.requestAccess(for: .contacts) else {
            throw FluidActError("FluidAct can't use Contacts. Ask the user to allow it in System Settings > Privacy & Security > Contacts.")
        }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let found = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
        if found.isEmpty { return "No contact matches “\(name)”." }
        return found.prefix(10).map { c in
            var parts = ["\(c.givenName) \(c.familyName)".trimmingCharacters(in: .whitespaces)]
            if !c.organizationName.isEmpty { parts.append("(\(c.organizationName))") }
            for p in c.phoneNumbers { parts.append("phone \(CNLabeledValue<NSString>.localizedString(forLabel: p.label ?? "")): \(p.value.stringValue)") }
            for e in c.emailAddresses { parts.append("email \(e.value as String)") }
            return parts.joined(separator: "  ")
        }.joined(separator: "\n") + (found.count > 10 ? "\n…and \(found.count - 10) more. Be more specific." : "")
    }

    // MARK: Notes

    /// The text goes to the script as arguments, never into its source, so nothing in it can run as a command.
    static let addNoteScript = """
    on run argv
        tell application "Notes" to make new note with properties {body:item 1 of argv}
        return "ok"
    end run
    """

    static let findNotesScript = """
    on run argv
        set wanted to item 1 of argv
        set out to {}
        tell application "Notes"
            set found to (every note whose name contains wanted)
            if (count of found) is 0 then set found to (every note whose plaintext contains wanted)
            repeat with n in found
                if (count of out) is 10 then exit repeat
                set t to plaintext of n
                if (length of t) > 300 then set t to text 1 thru 300 of t
                set end of out to (name of n) & " | " & ((modification date of n) as string) & " | " & t
            end repeat
        end tell
        set AppleScript's text item delimiters to linefeed & "---" & linefeed
        return out as string
    end run
    """

    /// Notes takes HTML. The first line becomes the title.
    static func noteHTML(title: String, body: String) -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? "<div><br></div>" : "<div>\(escape(String($0)))</div>" }
        return "<div><h1>\(escape(title))</h1></div>" + lines.joined()
    }

    func addNote(title: String, body: String) async throws -> String {
        _ = try await AppData.osascript(AppData.addNoteScript, [AppData.noteHTML(title: title, body: body)])
        return "Added the note “\(title)” to Notes"
    }

    func findNotes(_ text: String) async throws -> String {
        let out = try await AppData.osascript(AppData.findNotesScript, [text])
        return out.isEmpty ? "No notes match “\(text)”." : out
    }

    static func osascript(_ script: String, _ args: [String], timeout: Double = 20) async throws -> String {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script] + args
        p.standardOutput = out; p.standardError = err
        try p.run()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning {
            if Date() > deadline { p.terminate(); throw FluidActError("Notes took too long to answer") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationStatus == 0 else {
            let why = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if why.contains("-1743") { throw FluidActError("FluidAct isn't allowed to use Notes. Ask the user to allow it in System Settings > Privacy & Security > Automation.") }
            throw FluidActError("Notes didn't do it: \(why.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200))")
        }
        return text
    }
}
