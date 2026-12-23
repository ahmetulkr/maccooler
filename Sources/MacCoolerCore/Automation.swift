import Foundation

public enum Automation {
    public static let headlessAge: TimeInterval = 12 * 3_600

    public static func isCleanupDue(last: Date?, everyDays days: Int, now: Date = .now) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= Double(max(1, days)) * 86_400
    }

    public static func staleHeadless(_ roots: [ProcessRecord], now: Date = .now) -> [ProcessRecord] {
        roots.filter { now.timeIntervalSince($0.started) >= headlessAge }
    }
}

/// Fires once a condition has held for `sustain`, then stays quiet for `cooldown`.
public struct AlertGate: Sendable {
    let sustain: TimeInterval
    let cooldown: TimeInterval
    private var since: Date?
    private var lastFired: Date?

    public init(sustain: TimeInterval, cooldown: TimeInterval) {
        self.sustain = sustain
        self.cooldown = cooldown
    }

    public mutating func update(active: Bool, now: Date = .now) -> Bool {
        guard active else {
            since = nil
            return false
        }
        let start = since ?? now
        since = start
        guard now.timeIntervalSince(start) >= sustain else { return false }
        if let lastFired, now.timeIntervalSince(lastFired) < cooldown { return false }
        lastFired = now
        return true
    }
}
