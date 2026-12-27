import Foundation

public struct Bar: Sendable {
    public var start: Int64
    public var open: Int, high: Int, low: Int, close: Int
    public var buy = 0, sell = 0, unknown = 0
    /// Cumulative volume delta at the close of the bar.
    public var cvd = 0
    /// price -> (sell volume at bid, buy volume at ask). Kept only on 1 minute bars.
    public var footprint: [Int: (bid: Int, ask: Int)] = [:]
    public var volume: Int { buy + sell + unknown }
    public var delta: Int { buy - sell }
}

/// Builds bars on UTC boundaries from trades. A period without trades produces no bar: nothing is filled in.
public final class BarSeries {
    public let seconds: Int64
    public private(set) var closed: [Bar] = []
    public private(set) var current: Bar?
    private let keep: Int
    private let withFootprint: Bool

    public init(seconds: Int64, keep: Int = 1500, footprint: Bool = false) {
        self.seconds = seconds; self.keep = keep; self.withFootprint = footprint
    }
    public func boundary(_ ts: Int64) -> Int64 { ts - ts % (seconds * nsPerSec) }

    /// Closes the running bar when time has passed its end. Returns true when a bar closed.
    @discardableResult public func advance(to ts: Int64) -> Bool {
        guard let c = current, ts >= c.start + seconds * nsPerSec else { return false }
        closed.append(c); current = nil
        if closed.count > keep + 200 { closed.removeFirst(closed.count - keep) }
        return true
    }
    public func add(ts: Int64, price: Int, size: Int, aggressor: Aggressor, cvd: Int) {
        advance(to: ts)
        var b = current ?? Bar(start: boundary(ts), open: price, high: price, low: price, close: price)
        current = nil // keep the footprint dictionary uniquely referenced
        b.high = max(b.high, price); b.low = min(b.low, price); b.close = price; b.cvd = cvd
        switch aggressor {
        case .buy: b.buy += size
        case .sell: b.sell += size
        case .unknown: b.unknown += size
        }
        if withFootprint {
            switch aggressor {
            case .buy: b.footprint[price, default: (0, 0)].ask += size
            case .sell: b.footprint[price, default: (0, 0)].bid += size
            case .unknown: break
            }
        }
        current = b
    }
}

public enum TA {
    /// Average true range over the last n closed bars, in ticks. nil until enough bars exist.
    public static func atr(_ bars: [Bar], _ n: Int = 14) -> Double? {
        guard bars.count > n else { return nil }
        var sum = 0
        for i in (bars.count - n)..<bars.count {
            let b = bars[i], pc = bars[i - 1].close
            sum += max(b.high - b.low, abs(b.high - pc), abs(b.low - pc))
        }
        return Double(sum) / Double(n)
    }
    /// Kaufman efficiency ratio: 1 = straight line, 0 = no net movement.
    public static func efficiency(_ bars: [Bar], _ n: Int = 20) -> Double? {
        guard bars.count > n else { return nil }
        let s = bars.suffix(n + 1).map(\.close)
        var path = 0
        for i in 1..<s.count { path += abs(s[i] - s[i - 1]) }
        return path == 0 ? 0 : Double(abs(s.last! - s.first!)) / Double(path)
    }
    public struct Swing { public var index: Int; public var price: Int; public var isHigh: Bool; public var cvd: Int; public var ts: Int64 }
    /// Fractal swings: an extreme with `k` lower (higher) bars on both sides. Confirmed only after those bars closed.
    public static func swings(_ bars: [Bar], lookback: Int = 80, k: Int = 2) -> [Swing] {
        var out: [Swing] = []
        guard bars.count >= 2 * k + 1 else { return out }
        for i in max(k, bars.count - lookback)..<(bars.count - k) {
            let b = bars[i]
            var hi = true, lo = true
            for j in 1...k {
                if bars[i - j].high >= b.high || bars[i + j].high > b.high { hi = false }
                if bars[i - j].low <= b.low || bars[i + j].low < b.low { lo = false }
            }
            if hi { out.append(Swing(index: i, price: b.high, isHigh: true, cvd: b.cvd, ts: b.start)) }
            if lo { out.append(Swing(index: i, price: b.low, isHigh: false, cvd: b.cvd, ts: b.start)) }
        }
        return out
    }
    /// +1 higher highs and higher lows, -1 lower highs and lower lows, 0 otherwise.
    public static func trend(_ bars: [Bar]) -> Int {
        let s = swings(bars)
        let h = s.filter(\.isHigh).suffix(2).map(\.price), l = s.filter { !$0.isHigh }.suffix(2).map(\.price)
        guard h.count == 2, l.count == 2, let c = bars.last?.close else { return 0 }
        if h[1] > h[0], l[1] > l[0], c > l[1] { return 1 }
        if h[1] < h[0], l[1] < l[0], c < h[1] { return -1 }
        return 0
    }
}
