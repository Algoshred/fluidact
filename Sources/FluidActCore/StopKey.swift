import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Watches for Esc pressed twice. FluidAct refuses to send input unless this is working.
public final class StopKey {
    /// Marks events FluidAct sends, so its own Esc presses are not taken for the user's.
    static let tag: Int64 = 0x4A52565331
    /// Whether FluidAct sent this event itself.
    public static func sent(_ event: CGEvent?) -> Bool { event?.getIntegerValueField(.eventSourceUserData) == tag }

    private let onStop: () -> Void
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var last: Double?

    public init(onStop: @escaping () -> Void) { self.onStop = onStop }

    /// Whether Esc would be noticed now. Sets up the listener if permission was only just granted.
    public var isReady: Bool {
        // While a password field has secure input on, macOS hides key presses from every listener.
        if IsSecureEventInputEnabled() { return false }
        return lock.withLock {
            if let tap {
                if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
                return CGEvent.tapIsEnabled(tap: tap)
            }
            let callback: CGEventTapCallBack = { _, type, event, context in
                let me = Unmanaged<StopKey>.fromOpaque(context!).takeUnretainedValue()
                if type == .keyDown { me.handle(event, at: ProcessInfo.processInfo.systemUptime) }
                else if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { _ = me.isReady }
                return Unmanaged.passUnretained(event)
            }
            guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                            eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue, callback: callback,
                                            userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            tap = t
            return true
        }
    }

    func handle(_ event: CGEvent, at time: Double) {
        guard event.getIntegerValueField(.eventSourceUserData) != StopKey.tag,
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              event.getIntegerValueField(.keyboardEventKeycode) == 53 else { return }
        if let l = last, time - l <= 1 { last = nil; onStop() } else { last = time }
    }
}
