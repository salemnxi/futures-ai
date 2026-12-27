import Foundation

public let nsPerSec: Int64 = 1_000_000_000
public func nowNs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1e9) }
public func date(_ ns: Int64) -> Date { Date(timeIntervalSince1970: Double(ns) / 1e9) }

/// The two products this app covers. Prices are kept as integer ticks inside the engines,
/// so GC (0.10) and NQ (0.25) can never be mixed up by floating point rounding.
public enum Symbol: String, Codable, CaseIterable, Sendable {
    case GC, NQ

    public var tickSize: Double { self == .GC ? 0.10 : 0.25 }
    /// USD per 1.00 of price, one contract. GC = 100 troy oz, NQ = $20 x index.
    public var pointValue: Double { self == .GC ? 100 : 20 }
    public var tickValue: Double { tickSize * pointValue }
    public var decimals: Int { self == .GC ? 1 : 2 }
    public var exchange: String { self == .GC ? "COMEX" : "CME" }
    public var nameAr: String { self == .GC ? "الذهب" : "ناسداك" }
    /// Start of the opening range, minutes after midnight New York (08:20 COMEX pit open, 09:30 cash open).
    public var openingRangeStartNY: Int { self == .GC ? 8 * 60 + 20 : 9 * 60 + 30 }

    public func ticks(_ price: Double) -> Int { Int((price / tickSize).rounded()) }
    public func price(_ ticks: Int) -> Double { Double(ticks) / (self == .GC ? 10 : 4) }
    /// nil when the price is not a multiple of the tick: the caller must reject it, not round it.
    public func exactTicks(_ price: Double) -> Int? {
        guard price.isFinite, abs(price) < 1e9 else { return nil }
        let t = (price / tickSize).rounded()
        return abs(t * tickSize - price) < tickSize * 1e-3 ? Int(t) : nil
    }
    public func text(_ price: Double) -> String {
        Fmt.number(price, decimals)
    }
}

public enum Fmt {
    private static let lock = NSLock()
    private static var cache: [Int: NumberFormatter] = [:]
    public static func number(_ v: Double, _ decimals: Int) -> String {
        guard v.isFinite else { return "—" }
        lock.lock(); defer { lock.unlock() }
        let f: NumberFormatter
        if let c = cache[decimals] { f = c } else {
            f = NumberFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.numberStyle = .decimal
            f.usesGroupingSeparator = true
            f.groupingSeparator = ","
            f.groupingSize = 3
            f.minimumFractionDigits = decimals
            f.maximumFractionDigits = decimals
            cache[decimals] = f
        }
        return f.string(from: NSNumber(value: v)) ?? "—"
    }
    private static let dubai = TimeZone(identifier: "Asia/Dubai")!
    private static func df(_ s: String) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = dubai; f.dateFormat = s; return f
    }
    private static let hms = df("HH:mm:ss"), hm = df("HH:mm"), full = df("yyyy-MM-dd HH:mm:ss")
    /// All display times are Dubai time.
    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "ar_AE@numbers=latn"); f.timeZone = dubai; f.dateFormat = "EEEE d MMMM"; return f }()
    public static func arabicDay(_ ns: Int64) -> String { day.string(from: date(ns)) }
    public static func time(_ ns: Int64) -> String { hms.string(from: date(ns)) }
    public static func shortTime(_ ns: Int64) -> String { hm.string(from: date(ns)) }
    public static func dateTime(_ ns: Int64) -> String { full.string(from: date(ns)) }
}
