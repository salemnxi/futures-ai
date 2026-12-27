import Foundation

/// Decoder for Databento Binary Encoding, versions 2 and 3 (record layouts from github.com/databento/dbn).
public struct DBNDecoder {
    public enum Record {
        case mbo(orderID: UInt64, price: Int64, size: UInt32, flags: UInt8, action: UInt8, side: UInt8, ts: Int64, recv: Int64)
        case trade(price: Int64, size: UInt32, side: UInt8, flags: UInt8, ts: Int64, recv: Int64)
        case ohlcv(close: Int64, ts: Int64)
        case settlement(price: Int64, ts: Int64)
        case mapping(input: String, output: String)
        case system(String, code: UInt8)
        case error(String)
        case other(UInt8)
    }
    public static let undefPrice = Int64.max
    public enum Failure: Error, LocalizedError {
        case notDBN, version(UInt8), corrupt
        public var errorDescription: String? {
            switch self { case .notDBN: return "الملف ليس بصيغة DBN (إن كان مضغوطاً zst فاطلبه من Databento بدون ضغط)"; case .version(let v): return "إصدار DBN غير مدعوم: \(v)"; case .corrupt: return "سجل DBN تالف" }
        }
    }
    private var buf = [UInt8]()
    private var pos = 0
    private var gotMeta = false
    public init() {}

    public mutating func feed(_ d: Data) {
        if pos > 1 << 20 { buf.removeFirst(pos); pos = 0 }
        buf.append(contentsOf: d)
    }
    @inline(__always) private static func u<T: FixedWidthInteger>(_ p: UnsafeRawPointer, _ o: Int, _: T.Type) -> T { T(littleEndian: p.loadUnaligned(fromByteOffset: o, as: T.self)) }
    private static func str(_ p: UnsafeRawPointer, _ o: Int, _ n: Int) -> String {
        let b = UnsafeRawBufferPointer(start: p + o, count: n)
        return String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)
    }
    /// Calls `body(instrumentID, record)` for each complete record in the buffer.
    public mutating func drain(_ body: (UInt32, Record) -> Void) throws {
        if !gotMeta {
            guard buf.count - pos >= 8 else { return }
            guard buf[pos] == 0x44, buf[pos + 1] == 0x42, buf[pos + 2] == 0x4E else { throw Failure.notDBN }
            let v = buf[pos + 3]
            guard v == 2 || v == 3 else { throw Failure.version(v) }
            let len = Int(buf[pos + 4]) | Int(buf[pos + 5]) << 8 | Int(buf[pos + 6]) << 16 | Int(buf[pos + 7]) << 24
            guard len < 64 << 20 else { throw Failure.corrupt }
            guard buf.count - pos >= 8 + len else { return }
            pos += 8 + len; gotMeta = true
        }
        try buf.withUnsafeBytes { raw in
            let base = raw.baseAddress!
            while raw.count - pos >= 16 {
                let n = Int(raw[pos]) * 4
                guard n >= 16 else { throw Failure.corrupt }
                guard raw.count - pos >= n else { break }
                let p = base + pos
                let rtype = raw[pos + 1], inst = Self.u(p, 4, UInt32.self), ts = Int64(bitPattern: Self.u(p, 8, UInt64.self))
                var r = Record.other(rtype)
                switch rtype {
                case 0xA0 where n >= 56:
                    r = .mbo(orderID: Self.u(p, 16, UInt64.self), price: Self.u(p, 24, Int64.self), size: Self.u(p, 32, UInt32.self), flags: raw[pos + 36],
                             action: raw[pos + 38], side: raw[pos + 39], ts: ts, recv: Int64(bitPattern: Self.u(p, 40, UInt64.self)))
                case 0x00 where n >= 48:
                    if raw[pos + 28] == UInt8(ascii: "T") {
                        r = .trade(price: Self.u(p, 16, Int64.self), size: Self.u(p, 24, UInt32.self), side: raw[pos + 29], flags: raw[pos + 30], ts: ts, recv: Int64(bitPattern: Self.u(p, 32, UInt64.self)))
                    }
                case 0x20...0x23 where n >= 56: r = .ohlcv(close: Self.u(p, 40, Int64.self), ts: ts)
                case 0x18 where n >= 64:
                    // Offset of stat_type differs between v2 (i32 quantity) and v3 (i64 quantity).
                    let type = n >= 80 ? Self.u(p, 56, UInt16.self) : Self.u(p, 52, UInt16.self)
                    if type == 3 { r = .settlement(price: Self.u(p, 32, Int64.self), ts: ts) }
                case 0x16 where n >= 16 + 1 + 71 + 1 + 71 + 16: r = .mapping(input: Self.str(p, 17, 71), output: Self.str(p, 89, 71))
                case 0x15: r = .error(Self.str(p, 16, n >= 320 ? 302 : n - 16))
                case 0x17: r = .system(Self.str(p, 16, n >= 320 ? 303 : n - 16), code: n >= 320 ? raw[pos + 319] : 255)
                default: break
                }
                body(inst, r)
                pos += n
            }
        }
    }
}

/// Turns DBN records into market events for one instrument.
public struct DBNConverter {
    public let symbol: Symbol
    /// Trades come from the trades schema in live sessions; from the MBO stream in files that only hold MBO.
    public var tradesFromMBO: Bool
    public private(set) var rejected = 0
    public init(symbol: Symbol, tradesFromMBO: Bool) { self.symbol = symbol; self.tradesFromMBO = tradesFromMBO }

    public mutating func price(_ p: Int64) -> Int? {
        if p == DBNDecoder.undefPrice { return nil }
        let tick = symbol == .GC ? Int64(100_000_000) : 250_000_000
        guard p % tick == 0 else { rejected += 1; return nil }
        return Int(p / tick)
    }
    static func agg(_ s: UInt8) -> Aggressor { s == UInt8(ascii: "B") ? .buy : s == UInt8(ascii: "A") ? .sell : .unknown }

    public mutating func convert(_ r: DBNDecoder.Record, received: Int64?) -> MarketEvent? {
        switch r {
        case .trade(let px, let size, let side, let flags, let ts, let recv):
            guard let p = price(px) else { return nil }
            return MarketEvent(ts: ts, recv: received ?? recv, kind: .trade(price: p, size: Int(size), aggressor: Self.agg(side)), last: flags & 0x80 != 0)
        case .mbo(let id, let px, let size, let flags, let action, let side, let ts, let recv):
            let last = flags & 0x80 != 0, snap = flags & 0x20 != 0, rc = received ?? recv
            func ev(_ k: EventKind) -> MarketEvent { MarketEvent(ts: ts, recv: rc, kind: k, last: last, snapshot: snap) }
            let s: Side = side == UInt8(ascii: "B") ? .bid : .ask
            if flags & 0x04 != 0 { return ev(.gap("فجوة في قناة البورصة")) }
            switch action {
            case UInt8(ascii: "R"): return ev(.clearBook)
            case UInt8(ascii: "A"): return price(px).map { ev(.order(.add, id: id, side: s, price: $0, size: Int(size))) }
            case UInt8(ascii: "M"): return price(px).map { ev(.order(.modify, id: id, side: s, price: $0, size: Int(size))) }
            case UInt8(ascii: "C"): return ev(.order(.cancel, id: id, side: s, price: price(px) ?? 0, size: Int(size)))
            case UInt8(ascii: "F"): return price(px).map { ev(.fill(id: id, price: $0, size: Int(size))) }
            case UInt8(ascii: "T"): return tradesFromMBO ? price(px).map { ev(.trade(price: $0, size: Int(size), aggressor: Self.agg(side))) } : nil
            default: return nil
            }
        case .settlement(let px, let ts): return price(px).map { MarketEvent(ts: ts, recv: received ?? ts, kind: .settlement(price: $0)) }
        default: return nil
        }
    }
}
