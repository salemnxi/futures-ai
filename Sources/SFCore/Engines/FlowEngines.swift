import Foundation

/// Aggressive buying and selling per second, from executed trades only.
public final class PressureEngine {
    private struct Bucket { var sec: Int64 = -1; var buy = 0; var sell = 0; var unk = 0 }
    private static let n = 3600
    private var ring = [Bucket](repeating: Bucket(), count: PressureEngine.n)
    public private(set) var firstSec: Int64?
    public init() {}

    public func add(ts: Int64, size: Int, aggressor: Aggressor) {
        let s = ts / nsPerSec, i = Int(s % Int64(Self.n))
        if firstSec == nil { firstSec = s }
        if ring[i].sec != s { ring[i] = Bucket(sec: s) }
        switch aggressor {
        case .buy: ring[i].buy += size
        case .sell: ring[i].sell += size
        case .unknown: ring[i].unk += size
        }
    }
    private func sum(from: Int64, to: Int64) -> (Int, Int, Int) {
        var b = 0, s = 0, u = 0
        for sec in max(0, from)..<max(0, to) {
            let k = ring[Int(sec % Int64(Self.n))]
            if k.sec == sec { b += k.buy; s += k.sell; u += k.unk }
        }
        return (b, s, u)
    }
    /// Trailing window that ends with the current second.
    public func window(_ minutes: Int, now: Int64) -> PressureWindow {
        let end = now / nsPerSec + 1, len = Int64(minutes * 60)
        let (b, s, u) = sum(from: end - len, to: end)
        let covered = firstSec.map { Int(min(len, max(0, end - $0))) } ?? 0
        var prev: Double?
        if minutes <= 30, let f = firstSec, f <= end - 2 * len {
            let (pb, ps, _) = sum(from: end - 2 * len, to: end - len)
            if pb + ps > 0 { prev = Double(pb) / Double(pb + ps) }
        }
        return PressureWindow(minutes: minutes, buy: b, sell: s, unknown: u, coveredSec: covered, prevBuyShare: prev)
    }
}

/// Volume at price for the exchange day, with VWAP, POC and the 70% value area.
public final class VolumeProfileEngine {
    public private(set) var volume: [Int: Int] = [:]
    private var pv: Double = 0
    public private(set) var total = 0
    public init() {}
    public func reset() { volume.removeAll(keepingCapacity: true); pv = 0; total = 0 }
    public func add(price: Int, size: Int) { volume[price, default: 0] += size; pv += Double(price) * Double(size); total += size }
    public var vwap: Double? { total > 0 ? pv / Double(total) : nil }

    public func valueArea() -> (poc: Int, vah: Int, val: Int)? {
        guard total > 0, let maxV = volume.values.max() else { return nil }
        let poc = volume.filter { $0.value == maxV }.keys.min()!
        guard let lo = volume.keys.min(), let hi = volume.keys.max() else { return nil }
        var up = poc, dn = poc, acc = maxV
        let need = Int((Double(total) * 0.70).rounded(.up))
        while acc < need, up < hi || dn > lo {
            let vu = up < hi ? (volume[up + 1] ?? 0) + (up + 1 < hi ? volume[up + 2] ?? 0 : 0) : -1
            let vd = dn > lo ? (volume[dn - 1] ?? 0) + (dn - 1 > lo ? volume[dn - 2] ?? 0 : 0) : -1
            if vu >= vd { let s = min(2, hi - up); acc += vu; up += s } else { let s = min(2, dn - lo); acc += vd; dn -= s }
        }
        return (poc, up, dn)
    }
}

/// Diagonal bid/ask imbalance on a footprint bar.
public enum FootprintEngine {
    public static func stacked(_ bar: Bar, ratio: Double, count: Int, minVolume: Int) -> (buy: [Int], sell: [Int]) {
        guard bar.high > bar.low else { return ([], []) }
        func runs(_ test: (Int) -> Bool) -> [Int] {
            var out: [Int] = [], run: [Int] = []
            for p in bar.low...bar.high {
                if test(p) { run.append(p) } else { if run.count >= count { out += run }; run = [] }
            }
            if run.count >= count { out += run }
            return out
        }
        let f = bar.footprint
        let buy = runs { p in let a = f[p]?.ask ?? 0, b = f[p - 1]?.bid ?? 0; return a >= minVolume && Double(a) >= ratio * Double(max(b, 1)) }
        let sell = runs { p in let b = f[p]?.bid ?? 0, a = f[p + 1]?.ask ?? 0; return b >= minVolume && Double(b) >= ratio * Double(max(a, 1)) }
        return (buy, sell)
    }
}

/// Heavy aggressive volume at a window extreme that fails to push price through.
public final class AbsorptionEngine {
    private struct T { var ts: Int64; var price: Int; var size: Int; var agg: Aggressor }
    private var q: [T] = []
    private var head = 0
    private var lastEmit: [Int: Int64] = [:]
    public init() {}

    public func add(ts: Int64, price: Int, size: Int, aggressor: Aggressor) { q.append(T(ts: ts, price: price, size: size, agg: aggressor)) }

    /// `baseline` = typical volume traded at one price in one minute (median of the last 30 bars).
    public func detect(now: Int64, windowSec: Int, multiple: Double, baseline: Double?) -> [(price: Int, size: Int, dir: Direction)] {
        let cut = now - Int64(windowSec) * nsPerSec
        while head < q.count, q[head].ts < cut { head += 1 }
        if head > 4096 { q.removeFirst(head); head = 0 }
        guard let base = baseline, head < q.count else { return [] }
        var sells: [Int: Int] = [:], buys: [Int: Int] = [:], lo = Int.max, hi = Int.min
        for t in q[head...] {
            lo = min(lo, t.price); hi = max(hi, t.price)
            if t.agg == .sell { sells[t.price, default: 0] += t.size } else if t.agg == .buy { buys[t.price, default: 0] += t.size }
        }
        let last = q[q.count - 1].price, need = max(10, Int(base * multiple))
        var out: [(Int, Int, Direction)] = []
        for p in lo...min(lo + 1, hi) { if let v = sells[p], v >= need, last >= p + 2 { out.append((p, v, .long)) } }
        for p in max(hi - 1, lo)...hi { if let v = buys[p], v >= need, last <= p - 2 { out.append((p, v, .short)) } }
        return out.filter { e in
            if let l = lastEmit[e.0], now - l < Int64(windowSec) * nsPerSec { return false }
            lastEmit[e.0] = now
            if lastEmit.count > 500 { lastEmit = lastEmit.filter { now - $0.value < 600 * nsPerSec } }
            return true
        }
    }
}

/// Resting orders that execute more than they ever displayed.
public final class IcebergEngine {
    private struct St { var executed: Int; var maxShown: Int; var reported: Bool }
    private var byOrder: [UInt64: St] = [:]
    private var byLevel: [Int: (executed: Int, maxShown: Int, since: Int64, reported: Bool)] = [:]
    public init() {}
    public func clear() { byOrder.removeAll(); byLevel.removeAll() }

    /// MBO: the same exchange order id fills for more than its largest displayed size. This is observed, not inferred.
    public func fill(id: UInt64, size: Int, order: OrderBook.Order?) -> (shown: Int, executed: Int, side: Side, price: Int)? {
        guard let o = order else { return nil }
        var s = byOrder[id] ?? St(executed: 0, maxShown: o.size, reported: false)
        s.maxShown = max(s.maxShown, o.size); s.executed += size
        let hit = s.executed > s.maxShown && !s.reported
        if hit { s.reported = true }
        byOrder[id] = s
        if byOrder.count > 50_000 { byOrder.removeAll(keepingCapacity: true) }
        return hit ? (s.maxShown, s.executed, o.side, o.price) : nil
    }
    public func remove(id: UInt64) { byOrder[id] = nil }

    /// MBP: executions at a level exceed twice the largest size it displayed while the level is still there. An estimate.
    public func levelTrade(ts: Int64, price: Int, size: Int, shown: Int) -> (shown: Int, executed: Int)? {
        var s = byLevel[price] ?? (0, shown, ts, false)
        if ts - s.since > 60 * nsPerSec { s = (0, shown, ts, false) }
        s.executed += size; s.maxShown = max(s.maxShown, shown)
        let hit = !s.reported && shown > 0 && s.maxShown >= 5 && s.executed > 2 * s.maxShown
        if hit { s.reported = true }
        byLevel[price] = s
        if byLevel.count > 5_000 { byLevel = byLevel.filter { ts - $0.value.since < 120 * nsPerSec } }
        return hit ? (s.maxShown, s.executed) : nil
    }
}

/// Strongest resting levels, over the whole book the source delivers. No fixed price range.
public final class LiquidityEngine {
    private struct Key: Hashable { var side: Side; var price: Int }
    private var history: [Key: [(sec: Int64, size: Int)]] = [:]
    private var executed: [Int: [(sec: Int64, size: Int)]] = [:]
    public static let compareSec: Int64 = 30
    public init() {}
    public func clear() { history.removeAll() }

    public func trade(ts: Int64, price: Int, size: Int) { executed[price, default: []].append((ts / nsPerSec, size)) }

    public func sample(_ book: OrderBook, now: Int64) {
        let sec = now / nsPerSec
        for (side, levels) in [(Side.bid, book.bids), (.ask, book.asks)] {
            // Track the largest levels, plus every level already tracked so that a pulled level is seen shrinking.
            for (p, l) in Self.largest(levels, 40, near: 0) { history[Key(side: side, price: p), default: []].append((sec, l.size)) }
        }
        let topKeys = history.keys
        for k in topKeys {
            var h = history[k]!
            if h.last!.sec != sec { h.append((sec, book.level(k.side, k.price)?.size ?? 0)) }
            if sec - h[0].sec > Self.compareSec + 15 { h.removeAll { sec - $0.sec > Self.compareSec + 5 } }
            history[k] = h.isEmpty || h.allSatisfy({ $0.size == 0 }) ? nil : h
        }
        if sec % 15 == 0 {
            for (p, v) in executed { let f = v.filter { sec - $0.sec <= Self.compareSec }; executed[p] = f.isEmpty ? nil : f }
        }
    }

    /// The k largest levels in one pass. Ties go to the price closest to `near`.
    static func largest(_ levels: [Int: OrderBook.Level], _ k: Int, near: Int) -> [(Int, OrderBook.Level)] {
        var a: [(Int, OrderBook.Level)] = []; a.reserveCapacity(k + 1)
        func before(_ x: (Int, OrderBook.Level), _ y: (Int, OrderBook.Level)) -> Bool {
            if x.1.size != y.1.size { return x.1.size > y.1.size }
            let dx = abs(x.0 - near), dy = abs(y.0 - near); return dx == dy ? x.0 < y.0 : dx < dy
        }
        for (p, l) in levels {
            if a.count == k, !before((p, l), a[k - 1]) { continue }
            var i = a.count
            while i > 0, before((p, l), a[i - 1]) { i -= 1 }
            a.insert((p, l), at: i)
            if a.count > k { a.removeLast() }
        }
        return a
    }

    func state(_ side: Side, _ price: Int, _ size: Int, now: Int64) -> LiquidityState {
        let sec = now / nsPerSec
        guard let h = history[Key(side: side, price: price)], let old = h.last(where: { sec - $0.sec >= Self.compareSec }) else { return .new }
        guard old.size > 0 else { return .new }
        let r = Double(size) / Double(old.size)
        if r > 1.2 { return .growing }
        if r < 0.8 {
            let ex = (executed[price] ?? []).filter { sec - $0.sec <= Self.compareSec }.reduce(0) { $0 + $1.size }
            return Double(ex) >= 0.5 * Double(old.size - size) ? .filling : .pulling
        }
        return .stable
    }

    public func strongest(_ book: OrderBook, side: Side, symbol: Symbol, reference: Double, now: Int64, separation: Int, count: Int = 3) -> [LiquidityLevel] {
        let levels = side == .bid ? book.bids : book.asks
        // Each pick can exclude at most 2*separation-2 neighbours, so this many candidates always suffice.
        let need = (count - 1) * (2 * separation - 1) + 1
        var picked: [(Int, OrderBook.Level)] = []
        for (p, l) in Self.largest(levels, need, near: symbol.ticks(reference)) {
            if picked.contains(where: { abs($0.0 - p) < separation }) { continue }
            picked.append((p, l))
            if picked.count == count { break }
        }
        return picked.sorted { $0.0 > $1.0 }.map { p, l in
            LiquidityLevel(side: side, price: symbol.price(p), size: l.size, orders: l.orders,
                           distance: symbol.price(p) - reference, state: state(side, p, l.size, now: now))
        }
    }
}
