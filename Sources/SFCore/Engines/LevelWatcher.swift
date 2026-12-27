import Foundation

public struct RefLevel: Equatable, Sendable {
    public var id: String
    public var name: String
    public var price: Int
    /// +1 resistance type (a high), -1 support type (a low), 0 neutral (POC, VWAP).
    public var kind: Int
}

/// Follows price around fixed reference levels and reports sweeps and failed breakouts.
public final class LevelWatcher {
    public struct Hit { public var level: RefLevel; public var ts: Int64; public var extreme: Int; public var dir: Direction }
    private struct St { var beyondSince: Int64?; var extreme: Int; var closedBeyondAt: Int64?; var volume: Int }
    private var st: [String: St] = [:]
    public private(set) var levels: [RefLevel] = []
    public private(set) var sweeps: [Hit] = []
    public private(set) var failed: [Hit] = []
    public init() {}

    public func set(_ new: [RefLevel]) {
        levels = new
        let ids = Set(new.map { "\($0.id)@\($0.price)" })
        if st.count > ids.count + 50 { st = st.filter { ids.contains($0.key) } }
    }
    /// Every trade. A sweep = price trades beyond the level, then back inside within the time limit.
    public func trade(ts: Int64, price: Int, size: Int, returnSec: Int, maxDepth: Int) {
        for l in levels where l.kind != 0 {
            let beyond = (price - l.price) * l.kind
            guard abs(price - l.price) <= maxDepth * 2 else { continue }
            let key = "\(l.id)@\(l.price)"
            if beyond > 0 {
                var s = st[key] ?? St(beyondSince: nil, extreme: price, closedBeyondAt: nil, volume: 0)
                if s.beyondSince == nil { s.beyondSince = ts; s.extreme = price; s.volume = 0 }
                if (price - s.extreme) * l.kind > 0 { s.extreme = price }
                s.volume += size
                st[key] = s
            } else if beyond < 0, var s = st[key], let since = s.beyondSince {
                let depth = (s.extreme - l.price) * l.kind
                if ts - since <= Int64(returnSec) * nsPerSec, depth >= 2, depth <= maxDepth {
                    sweeps.append(Hit(level: l, ts: ts, extreme: s.extreme, dir: l.kind > 0 ? .short : .long))
                    if sweeps.count > 50 { sweeps.removeFirst(25) }
                }
                s.beyondSince = nil
                st[key] = s
            }
        }
    }
    /// Every closed 1 minute bar. A failed breakout = a close beyond the level, then a close back inside.
    public func close(_ bar: Bar, endTs: Int64, maxMinutes: Int) {
        for l in levels where l.kind != 0 {
            let key = "\(l.id)@\(l.price)"
            let beyond = (bar.close - l.price) * l.kind
            if beyond > 0 {
                var s = st[key] ?? St(beyondSince: nil, extreme: bar.close, closedBeyondAt: nil, volume: 0)
                if s.closedBeyondAt == nil { s.closedBeyondAt = endTs }
                let e = l.kind > 0 ? bar.high : bar.low
                if (e - s.extreme) * l.kind > 0 { s.extreme = e }
                st[key] = s
            } else if beyond < 0, var s = st[key], let at = s.closedBeyondAt {
                if endTs - at <= Int64(maxMinutes) * 60 * nsPerSec {
                    failed.append(Hit(level: l, ts: endTs, extreme: s.extreme, dir: l.kind > 0 ? .short : .long))
                    if failed.count > 50 { failed.removeFirst(25) }
                }
                s.closedBeyondAt = nil
                st[key] = s
            }
        }
    }
}
