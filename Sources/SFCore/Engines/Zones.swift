import Foundation

public enum ZoneState: String, Codable, Sendable {
    case waiting, inside, left, confirmed
    public var nameAr: String {
        switch self {
        case .waiting: return "انتظار وصول السعر"
        case .inside: return "السعر داخل المنطقة، دون تأكيد"
        case .left: return "لُمست وخرج السعر منها"
        case .confirmed: return "تأكدت بسيناريو نشط"
        }
    }
}
/// A price area where independent computed levels meet. It is a place to watch: only an active scenario confirms it.
public struct EntryZone: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var direction: Direction
    public var low: Double, high: Double
    public var invalidation: Double
    public var targets: [PriceTarget]
    public var basis: [String]
    public var state: ZoneState
    /// Signed distance from the price to the nearest edge; 0 inside.
    public var distance: Double
    public var againstTrend: Bool
    public var createdAt: Int64, touchedAt: Int64?
    public var reason: String { "التقاء " + basis.joined(separator: " مع ") + "." }
}
public struct EntryZones: Codable, Sendable, Equatable {
    public var buy: EntryZone?, sell: EntryZone?
    /// Why nothing is shown at all. nil while the engine is looking.
    public var blocked: String?
    public init(buy: EntryZone? = nil, sell: EntryZone? = nil, blocked: String? = nil) { self.buy = buy; self.sell = sell; self.blocked = blocked }
}

enum ZoneBuilder {
    struct Mark { var price: Int, name: String, group: String, weight: Int }
    static let reach = 4.0, spread = 0.4, minWidth = 0.3

    static func marks(_ c: StrategyContext, _ d: Direction) -> [Mark] {
        var m = c.levels.map { l in
            Mark(price: l.price, name: l.name, group: l.id.hasPrefix("sw:") ? "swing" : "session", weight: l.id.hasPrefix("s:day") || l.id.hasPrefix("s:week") ? 3 : 2)
        }
        if let v = c.vwap { m.append(Mark(price: Int(v.rounded()), name: "VWAP", group: "volume", weight: 2)) }
        if let p = c.profile { m += [(p.poc, "POC"), (p.vah, "VAH"), (p.val, "VAL")].map { Mark(price: $0.0, name: $0.1, group: "volume", weight: 2) } }
        for l in (d == .long ? c.buyLiq : c.sellLiq) where l.state != .pulling { m.append(Mark(price: c.symbol.ticks(l.price), name: "سيولة \(l.size) عقد", group: "book", weight: 2)) }
        return m
    }
    /// Kinds of level inside the zone. Two different kinds are the minimum.
    static func groups(_ m: [Mark]) -> Int { Set(m.map(\.group)).count }

    static func build(_ c: StrategyContext, _ d: Direction) -> EntryZone? {
        let a = c.atr5, all = marks(c, d)
        // Buy zones lie at or below the price, sell zones at or above it.
        let side = all.filter { let x = Double(c.price - $0.price) * d.sign; return x >= -0.1 * a && x <= reach * a }
        var best: (EntryZone, Double)?
        for s in side {
            let m = side.filter { let x = $0.price - s.price; return x >= 0 && Double(x) <= spread * a }
            guard groups(m) >= 2 else { continue }
            var lo = m.map(\.price).min()!, hi = m.map(\.price).max()!
            let pad = max(1, Int(((minWidth * a - Double(hi - lo)) / 2).rounded(.up)))
            lo -= pad; hi += pad
            guard let z = finish(c, d, lo, hi, m) else { continue }
            let dist = abs(Double(s.price - c.price)) / a
            let score = Double(groups(m)) * 3 + Double(m.map(\.weight).reduce(0, +)) - dist * 1.5
            if best == nil || score > best!.1 { best = (z, score) }
        }
        return best?.0
    }
    private static func finish(_ c: StrategyContext, _ d: Direction, _ lo: Int, _ hi: Int, _ m: [Mark]) -> EntryZone? {
        let near = d == .long ? hi : lo, far = d == .long ? lo : hi
        let stop = Int((Double(far) - d.sign * max(2, 2 * c.cfg.stopBufferATR * c.atr5)).rounded(d == .long ? .down : .up))
        let risk = Double(near - stop) * d.sign
        guard risk <= c.cfg.maxStopATR * c.atr5 else { return nil }
        let t = Array(Supervisor.targets(c, d, from: near, minDistance: c.cfg.minRewardRisk * risk).prefix(2))
        guard !t.isEmpty else { return nil }
        var names: [String] = [], kinds = Set<String>()
        for x in m.sorted(by: { ($0.weight, $1.name) > ($1.weight, $0.name) }) where kinds.insert(x.group).inserted { names.append(x.name) }
        let p = c.symbol
        return EntryZone(id: "\(p.rawValue)-\(d.rawValue)-\(c.now / nsPerSec)", direction: d, low: p.price(lo), high: p.price(hi), invalidation: p.price(stop), targets: t, basis: names,
                         state: .waiting, distance: 0, againstTrend: Double(c.trend15) * d.sign < 0 && Double(c.trend60) * d.sign < 0, createdAt: c.now, touchedAt: nil)
    }
    /// An issued zone keeps its numbers while two kinds of level still support it.
    static func holds(_ z: EntryZone, _ c: StrategyContext) -> Bool {
        let e = 0.15 * c.atr5, lo = Double(c.symbol.ticks(z.low)) - e, hi = Double(c.symbol.ticks(z.high)) + e
        let near = Double(c.symbol.ticks(z.direction == .long ? z.high : z.low))
        return Double(c.price) * z.direction.sign - near * z.direction.sign <= (reach + 1) * c.atr5 && groups(marks(c, z.direction).filter { Double($0.price) >= lo && Double($0.price) <= hi }) >= 2
    }
}
