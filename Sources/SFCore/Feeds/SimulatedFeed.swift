import Foundation

public struct SplitMix: RandomNumberGenerator {
    var s: UInt64
    public init(_ seed: UInt64) { s = seed }
    public mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func gauss() -> Double { (-2 * log(max(unit(), 1e-12))).squareRoot() * cos(2 * .pi * unit()) }
    mutating func int(_ r: ClosedRange<Int>) -> Int { r.lowerBound + Int(next() % UInt64(r.count)) }
}

/// Synthetic order-level market for the demo mode and for tests. Not a forecast and not derived from real prices:
/// the base values are round numbers on purpose and the app labels everything from here as simulation.
public final class SimMarket {
    public let symbol: Symbol
    var rng: SplitMix
    var fair: Double
    let sigma: Double
    var drift = 0.0
    var regimeEnd: Int64 = 0
    let book = OrderBook()
    var nextID: UInt64 = 1
    var fifo: [Int: [UInt64]] = [:]
    static let depth = 120

    /// false = pure random walk. Any strategy that shows an edge on it is reading the future.
    let trends: Bool

    public init(_ symbol: Symbol, seed: UInt64, trends: Bool = true) {
        self.symbol = symbol; self.trends = trends; rng = SplitMix(seed)
        fair = Double(symbol.ticks(symbol == .GC ? 1000 : 10000))
        sigma = symbol == .GC ? 0.9 : 1.6
    }
    private func regime(_ ts: Int64) {
        guard trends else { return }
        if ts >= regimeEnd { regimeEnd = ts + Int64(rng.int(15...50)) * 60 * nsPerSec; drift = [-0.05, -0.02, 0, 0, 0.02, 0.05][rng.int(0...5)] * sigma }
    }
    /// Past trades only, one step per second.
    public func history(from: Int64, to: Int64) -> [MarketEvent] {
        var out: [MarketEvent] = []
        var t = from - from % nsPerSec
        while t < to {
            regime(t)
            let before = fair
            fair += drift + sigma * rng.gauss()
            let up = fair > before
            for k in 0..<rng.int(0...3) {
                let agg: Aggressor = rng.unit() < (up ? 0.68 : 0.32) ? .buy : .sell
                out.append(MarketEvent(ts: t + Int64(k) * 200_000_000, recv: to, kind: .trade(price: Int(fair.rounded()), size: rng.int(1...6), aggressor: agg)))
            }
            t += nsPerSec
        }
        return out
    }
    private func add(_ side: Side, _ p: Int, _ size: Int, _ ts: Int64, _ out: inout [MarketEvent], snap: Bool = false) {
        let id = nextID; nextID += 1
        book.apply(.add, id: id, side: side, price: p, size: size)
        fifo[p, default: []].append(id)
        out.append(MarketEvent(ts: ts, recv: ts, kind: .order(.add, id: id, side: side, price: p, size: size), last: false, snapshot: snap))
    }
    private func size(_ p: Int) -> Int { p % 37 == 0 ? rng.int(60...140) : rng.int(2...14) }

    public func snapshot(ts: Int64) -> [MarketEvent] {
        var out = [MarketEvent(ts: ts, recv: ts, kind: .clearBook, last: false, snapshot: true)]
        let f = Int(fair.rounded())
        for i in 1...Self.depth { add(.bid, f - i, size(f - i), ts, &out, snap: true); add(.ask, f + i, size(f + i), ts, &out, snap: true) }
        out[out.count - 1].last = true
        return out
    }
    private func hit(_ side: Side, _ p: Int, _ want: Int, _ ts: Int64, _ out: inout [MarketEvent]) {
        var left = want
        while left > 0, let id = fifo[p]?.first {
            guard let o = book.orders[id] else { fifo[p]?.removeFirst(); continue }
            let q = min(left, o.size)
            out.append(MarketEvent(ts: ts, recv: ts, kind: .trade(price: p, size: q, aggressor: side == .ask ? .buy : .sell), last: false))
            out.append(MarketEvent(ts: ts, recv: ts, kind: .fill(id: id, price: p, size: q), last: false))
            out.append(MarketEvent(ts: ts, recv: ts, kind: .order(.cancel, id: id, side: side, price: p, size: q), last: false))
            book.apply(.cancel, id: id, side: side, price: p, size: q)
            if q == o.size { fifo[p]?.removeFirst() }
            left -= q
        }
        if fifo[p]?.isEmpty == true { fifo[p] = nil }
    }
    /// `dt` seconds of market.
    public func step(ts: Int64, dt: Double) -> [MarketEvent] {
        regime(ts)
        var out: [MarketEvent] = []
        fair += drift * dt + sigma * dt.squareRoot() * rng.gauss()
        let f = Int(fair.rounded())
        while let a = book.bestAsk, a <= f { hit(.ask, a, book.level(.ask, a)!.size, ts, &out) }
        while let b = book.bestBid, b >= f { hit(.bid, b, book.level(.bid, b)!.size, ts, &out) }
        // Refill up to one tick from fair value.
        for p in stride(from: f - 1, to: (book.bestBid ?? f - 2), by: -1) { add(.bid, p, size(p), ts, &out) }
        for p in stride(from: f + 1, to: (book.bestAsk ?? f + 2), by: 1) { add(.ask, p, size(p), ts, &out) }
        if rng.unit() < 0.5 {
            let buy = rng.unit() < 0.5 + (drift > 0 ? 0.08 : drift < 0 ? -0.08 : 0)
            if let p = buy ? book.bestAsk : book.bestBid, let l = book.level(buy ? .ask : .bid, p), l.size > 1 { hit(buy ? .ask : .bid, p, min(rng.int(1...4), l.size - 1), ts, &out) }
        }
        for _ in 0..<3 {
            let side: Side = rng.unit() < 0.5 ? .bid : .ask, off = rng.int(1...60)
            let p = side == .bid ? f - off : f + off
            if rng.unit() < 0.5 { if (book.level(side, p)?.size ?? 0) < 30 { add(side, p, rng.int(1...8), ts, &out) } }
            else if let ids = fifo[p], ids.count > 1, let o = book.orders[ids.last!], o.side == side {
                out.append(MarketEvent(ts: ts, recv: ts, kind: .order(.cancel, id: ids.last!, side: side, price: p, size: o.size), last: false))
                book.apply(.cancel, id: ids.last!, side: side, price: p, size: o.size); fifo[p]!.removeLast()
            }
        }
        for i in Self.depth - 5...Self.depth {
            if book.level(.bid, f - i) == nil { add(.bid, f - i, size(f - i), ts, &out) }
            if book.level(.ask, f + i) == nil { add(.ask, f + i, size(f + i), ts, &out) }
        }
        if out.isEmpty { out.append(MarketEvent(ts: ts, recv: ts, kind: .heartbeat)) }
        out[out.count - 1].last = true
        return out
    }
}

public final class SimulatedFeed: MarketFeed {
    private var timer: DispatchSourceTimer?
    private let q = DispatchQueue(label: "sim.feed")
    private let seed: UInt64
    public init(seed: UInt64 = UInt64(Date().timeIntervalSince1970)) { self.seed = seed }

    public func start(_ sink: FeedSink) {
        q.async { [self] in
            sink.state(.connecting)
            let now = nowNs()
            var ms: [SimMarket] = []
            for (i, s) in Symbol.allCases.enumerated() {
                let m = SimMarket(s, seed: seed &+ UInt64(i) &* 977)
                sink.source(s, SourceInfo(provider: "محاكاة داخلية", contract: "\(s.rawValue)-SIM", kind: .simulated, hasMBO: true))
                sink.events(s, [MarketEvent(ts: now, recv: now, kind: .backfill(true))])
                sink.events(s, m.history(from: now - 50 * 3600 * nsPerSec, to: now - nsPerSec))
                sink.events(s, m.snapshot(ts: nowNs()) + [MarketEvent(ts: now, recv: nowNs(), kind: .backfill(false))])
                ms.append(m)
            }
            sink.state(.connected)
            var last = nowNs()
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1)
            t.setEventHandler {
                let n = nowNs(), dt = min(2, Double(n - last) / 1e9); last = n
                for m in ms { sink.events(m.symbol, m.step(ts: n, dt: dt)) }
            }
            t.resume(); timer = t
        }
    }
    public func stop() { q.sync { timer?.cancel(); timer = nil } }
}
