import Foundation

public enum Side: String, Codable, Sendable { case bid = "B", ask = "A" }
public enum Aggressor: String, Codable, Sendable { case buy, sell, unknown }
public enum Direction: String, Codable, Sendable {
    case long, short
    public var sign: Double { self == .long ? 1 : -1 }
    public var opposite: Direction { self == .long ? .short : .long }
    public var nameAr: String { self == .long ? "صعودي" : "هبوطي" }
}
public enum OrderAction: String, Codable, Sendable { case add = "A", modify = "M", cancel = "C" }

public enum EventKind: Sendable {
    /// Executed trade. `aggressor` is what the exchange or provider reported, never guessed.
    case trade(price: Int, size: Int, aggressor: Aggressor)
    /// Individual resting order (MBO).
    case order(OrderAction, id: UInt64, side: Side, price: Int, size: Int)
    /// Fill of a known resting order. Does not change the book by itself.
    case fill(id: UInt64, price: Int, size: Int)
    /// Absolute size at a price (MBP). size 0 removes the level.
    case level(side: Side, price: Int, size: Int)
    case clearBook
    case settlement(price: Int)
    /// The source says messages were lost. Everything derived from the book is suspect until it is rebuilt.
    case gap(String)
    /// Start or end of a catch-up of past trades. No signals are produced while it runs.
    case backfill(Bool)
    case heartbeat
}

public struct MarketEvent: Sendable {
    /// Exchange time where the source gives one, UTC nanoseconds.
    public var ts: Int64
    /// When this Mac received it.
    public var recv: Int64
    public var kind: EventKind
    /// Last message of an exchange event: the book is consistent only after it.
    public var last: Bool
    /// Order book snapshot, not a live change.
    public var snapshot: Bool
    public init(ts: Int64, recv: Int64, kind: EventKind, last: Bool = true, snapshot: Bool = false) {
        self.ts = ts; self.recv = recv; self.kind = kind; self.last = last; self.snapshot = snapshot
    }
}

public enum DataKind: String, Codable, Sendable {
    case live, delayed, historical, simulated
    public var nameAr: String {
        switch self {
        case .live: return "مباشرة"
        case .delayed: return "متأخرة"
        case .historical: return "تاريخية"
        case .simulated: return "محاكاة"
        }
    }
}

public struct SourceInfo: Codable, Sendable, Equatable {
    public var provider: String
    public var contract: String
    public var kind: DataKind
    public var hasMBO: Bool
    public init(provider: String, contract: String, kind: DataKind, hasMBO: Bool) {
        self.provider = provider; self.contract = contract; self.kind = kind; self.hasMBO = hasMBO
    }
}

public enum FeedState: Equatable, Sendable {
    case idle, connecting, connected, reconnecting(String), failed(String)
    public var nameAr: String {
        switch self {
        case .idle: return "غير متصل"
        case .connecting: return "جارٍ الاتصال"
        case .connected: return "متصل"
        case .reconnecting: return "إعادة اتصال"
        case .failed: return "تعذر الاتصال"
        }
    }
    public var detail: String? {
        switch self { case .reconnecting(let s), .failed(let s): return s; default: return nil }
    }
}

public struct FeedSink {
    public var events: (Symbol, [MarketEvent]) -> Void
    public var state: (FeedState) -> Void
    public var source: (Symbol, SourceInfo) -> Void
    /// Background price of a related market (name, close, event time).
    public var related: (String, Double, Int64) -> Void
    public init(events: @escaping (Symbol, [MarketEvent]) -> Void, state: @escaping (FeedState) -> Void,
                source: @escaping (Symbol, SourceInfo) -> Void, related: @escaping (String, Double, Int64) -> Void) {
        self.events = events; self.state = state; self.source = source; self.related = related
    }
}

public protocol MarketFeed: AnyObject {
    func start(_ sink: FeedSink)
    func stop()
}
