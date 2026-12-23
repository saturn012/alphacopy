import CoreGraphics
import Foundation

enum SessionObservation: Equatable {
    case active, locked, unknown

    static func sample() -> Self {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return .unknown }
        // On current macOS the lock field is usually absent when unlocked. It is
        // not an API contract: positive console, login and display evidence is
        // also required; a known lock needs its own recovery event.
        let lockKey = "CGSSessionScreenIsLocked"
        if let value = session[lockKey] {
            guard let locked = value as? Bool else { return .unknown }
            if locked { return .locked }
        }
        let display = CGMainDisplayID()
        guard session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session[kCGSessionLoginDoneKey as String] as? Bool == true,
              session[kCGSessionUserIDKey as String] as? UInt32 == getuid(),
              display != 0, CGDisplayIsAsleep(display) == 0 else { return .unknown }
        return .active
    }
}

struct SessionProtection {
    enum Reason: Hashable { case display, sleep, inactive, lock }
    enum Decision: Equatable { case keep, hide, restore }

    private var reasons: Set<Reason> = []
    private var hidden = false
    private var goodSamples = 0

    mutating func protect(_ reason: Reason) {
        reasons.insert(reason)
        hidden = true
        goodSamples = 0
    }

    mutating func recovered(_ reason: Reason) {
        if reasons.remove(reason) != nil { goodSamples = 0 }
    }

    mutating func validate(_ observation: SessionObservation, advanceRecovery: Bool = false) -> Decision {
        if observation == .locked {
            protect(.lock)
        }
        guard observation == .active, reasons.isEmpty else {
            hidden = true
            goodSamples = 0
            return .hide
        }
        guard hidden else { return .keep }
        guard advanceRecovery else { return .hide }
        goodSamples += 1
        guard goodSamples >= 2 else { return .hide }
        hidden = false
        goodSamples = 0
        return .restore
    }
}
