import Foundation

/// Decides which alerts reach the user: same key once per cooldown, and a cap over all alerts.
public final class AlertGate {
    public var enabled: Set<AlertKind>
    private var last: [String: Int64] = [:]
    private var recent: [Int64] = []
    private let lock = NSLock()
    public init(enabled: Set<AlertKind> = Set(AlertKind.allCases)) { self.enabled = enabled }

    static func cooldown(_ k: AlertKind) -> Int64 {
        switch k {
        case .scenarioReady, .scenarioChanged: return 60
        case .entryZone: return 900
        case .news: return 3600
        case .pressureShift: return 600
        case .liquidityNear: return 1800
        case .sessionBreak: return 1800
        case .dataLoss: return 300
        }
    }
    public func allow(_ a: AlertEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard enabled.contains(a.kind) else { return false }
        if let t = last[a.key], a.ts - t < Self.cooldown(a.kind) * nsPerSec { return false }
        recent.removeAll { a.ts - $0 > 300 * nsPerSec }
        let vital = a.kind == .scenarioReady || a.kind == .scenarioChanged || a.kind == .dataLoss
        if !vital, recent.count >= 4 { return false }
        last[a.key] = a.ts; if !vital { recent.append(a.ts) }
        if last.count > 1000 { last = last.filter { a.ts - $0.value < 7200 * nsPerSec } }
        return true
    }
}
