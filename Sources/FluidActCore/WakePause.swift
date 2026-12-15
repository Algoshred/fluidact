import AppKit
import CoreAudio
import IOKit.ps

/// Why the wake phrase isn't being listened for right now, though it is turned on.
public enum WakePause: Equatable {
    case away, microphone(String), battery

    public var text: String {
        switch self {
        case .away: return "paused while you're away"
        case .microphone(let app): return "paused while \(app) uses the microphone"
        case .battery: return "paused on battery"
        }
    }

    /// `idle` is seconds since the last mouse or keyboard use, and `micUsers` the other apps recording now.
    public static func reason(idle: Double, micUsers: [String], onBattery: Bool, config: Config) -> WakePause? {
        if config.wakePausesForCalls, let app = micUsers.first { return .microphone(app) }
        if config.wakePausesOnBattery, onBattery { return .battery }
        if config.wakeAwayMinutes > 0, idle >= Double(config.wakeAwayMinutes) * 60 { return .away }
        return nil
    }
}

/// What the Mac is doing, for deciding when to listen.
public enum Presence {
    /// Seconds since the user last moved the mouse, typed, clicked or scrolled.
    public static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    public static var onBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }

    /// Other apps recording from a microphone now, by name. Only apps with windows count, such as a call or a recorder:
    /// background parts of macOS may keep the microphone open for their own reasons.
    public static func appsUsingMicrophone() -> [String] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return [] }
        func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
            var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var v = initial, s = UInt32(MemoryLayout<T>.size)
            return AudioObjectGetPropertyData(object, &a, 0, nil, &s, &v) == noErr ? v : nil
        }
        return processes.compactMap { p in
            guard value(p, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1, let pid = value(p, kAudioProcessPropertyPID, pid_t(0)),
                  pid != getpid(), let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return nil }
            return app.localizedName ?? "another app"
        }
    }
}
