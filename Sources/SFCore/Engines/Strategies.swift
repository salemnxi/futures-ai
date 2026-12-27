import Foundation

/// Everything a strategy may look at. All of it is known at `now`; nothing from later bars.
public struct StrategyContext {
    public var symbol: Symbol
    public var cfg: EngineConfig
    public var now: Int64
    public var price: Int
    public var bars1: [Bar], bars5: [Bar], bars15: [Bar], bars60: [Bar]
    public var atr1: Double, atr5: Double
    public var trend15: Int, trend60: Int
    public var efficiency: Double?
    public var vwap: Double?
    public var profile: (poc: Int, vah: Int, val: Int)?
    public var levels: [RefLevel]
    public var p1: PressureWindow, p5: PressureWindow
    public var sellLiq: [LiquidityLevel], buyLiq: [LiquidityLevel]
    public var absorptions: [FlowMark], icebergs: [FlowMark], divergences: [FlowMark]
    public var sweeps: [LevelWatcher.Hit], failed: [LevelWatcher.Hit]
    public var opening: (high: Int, low: Int, end: Int64)?
    public var stacked: (buy: [Int], sell: [Int])

    func age(_ ts: Int64) -> Double { Double(now - ts) / 60e9 }
    /// Share of aggressive volume on the side of `d`.
    func share(_ w: PressureWindow, _ d: Direction) -> Double? { w.buyShare.map { d == .long ? $0 : 1 - $0 } }
}

public struct SetupCandidate {
    public var strategy: StrategyID
    public var dir: Direction
    public var evidence: [Evidence]
    /// Structural price that proves the idea wrong, before the volatility buffer.
    public var structuralStop: Int
    public var reason: String
    public var requiredMet: Bool { evidence.filter(\.required).allSatisfy(\.met) }
    public var groupsMet: Int { Set(evidence.filter(\.met).map(\.group)).count }
}

/// The seven monitored models. Each returns nil unless price is at a location that model cares about.
public enum Strategies {
    static func common(_ c: StrategyContext, _ d: Direction) -> [Evidence] {
        let liq = d == .long ? c.buyLiq : c.sellLiq
        let near = liq.contains { abs($0.distance) <= 1.5 * c.atr5 * c.symbol.tickSize && $0.state != .pulling }
        let ice = c.icebergs.contains { $0.direction == d && c.age($0.ts) <= 10 }
        let ctx = d == .long ? (c.trend15 > 0 || c.trend60 > 0) : (c.trend15 < 0 || c.trend60 < 0)
        return [
            Evidence("سيولة معلقة قريبة داعمة", .liquidity, near || ice),
            Evidence("سياق الساعة أو 15 دقيقة موافق", .context, ctx),
        ]
    }
    static func flow(_ c: StrategyContext, _ d: Direction, required: Bool = true) -> Evidence {
        Evidence("ضغط آخر دقيقة موافق", .flow, (c.share(c.p1, d) ?? 0) >= c.cfg.pressureConfirm, required: required)
    }
    /// The last closed 1 minute bar closed in direction d and beyond the previous bar's extreme.
    static func trigger1m(_ c: StrategyContext, _ d: Direction) -> Bool {
        guard c.bars1.count >= 2 else { return false }
        let a = c.bars1[c.bars1.count - 2], b = c.bars1[c.bars1.count - 1]
        return d == .long ? b.close > a.high && b.close > b.open : b.close < a.low && b.close < b.open
    }

    public static func evaluate(_ id: StrategyID, _ c: StrategyContext) -> SetupCandidate? {
        switch id {
        case .absorptionReversal: return absorption(c)
        case .failedBreakout: return failedBreakout(c)
        case .vwapReclaim: return vwap(c)
        case .trendPullback: return pullback(c)
        case .sweepReversal: return sweep(c)
        case .openingRangeBreakout: return opening(c)
        case .sessionRejection: return rejection(c)
        }
    }

    static func absorption(_ c: StrategyContext) -> SetupCandidate? {
        guard let m = c.absorptions.last(where: { c.age($0.ts) <= 4 }) else { return nil }
        let d = m.direction, p = c.symbol.ticks(m.price)
        let loc = c.levels.first { Double(abs($0.price - p)) <= 0.5 * c.atr5 }
        let liqNear = (c.sellLiq + c.buyLiq).contains { abs($0.price - m.price) <= 0.3 * c.atr5 * c.symbol.tickSize }
        let moved = Double(c.price - p) * d.sign >= 0.25 * c.atr1
        let div = c.divergences.contains { $0.direction == d && c.age($0.ts) <= 20 }
        return SetupCandidate(strategy: .absorptionReversal, dir: d, evidence: [
            Evidence("امتصاص \(m.size) عقد عند \(c.symbol.text(m.price))", .flow, true, required: true),
            Evidence("الموقع عند مستوى مرجعي أو سيولة", .location, loc != nil || liqNear, required: true),
            Evidence("ابتعاد السعر عن منطقة الامتصاص", .structure, moved && trigger1m(c, d), required: true),
            Evidence("تباعد الدلتا", .flow, div),
        ] + common(c, d), structuralStop: p, reason: "امتصاص \(d == .long ? "بيع" : "شراء") عدواني عند \(c.symbol.text(m.price))\(loc.map { " قرب \($0.name)" } ?? "") مع ارتداد السعر.")
    }

    static func failedBreakout(_ c: StrategyContext) -> SetupCandidate? {
        guard let h = c.failed.last(where: { c.age($0.ts) <= 4 }) else { return nil }
        let inside = Double(h.level.price - c.price) * Double(h.level.kind) > 0
        guard inside else { return nil }
        return SetupCandidate(strategy: .failedBreakout, dir: h.dir, evidence: [
            Evidence("إغلاق خارج \(h.level.name) ثم عودة", .location, true, required: true),
            Evidence("إغلاق دقيقة مؤكد داخل النطاق", .structure, trigger1m(c, h.dir), required: true),
            flow(c, h.dir),
        ] + common(c, h.dir), structuralStop: h.extreme, reason: "فشل اختراق \(h.level.name) عند \(c.symbol.text(c.symbol.price(h.level.price))) وعاد السعر إلى الداخل.")
    }

    static func sweep(_ c: StrategyContext) -> SetupCandidate? {
        guard let h = c.sweeps.last(where: { c.age($0.ts) <= 4 }) else { return nil }
        guard Double(h.level.price - c.price) * Double(h.level.kind) > 0 else { return nil }
        let vol = c.bars1.suffix(20).map { Double($0.volume) }
        let avg = vol.reduce(0, +) / Double(max(1, vol.count)), burst = (vol.suffix(3).max() ?? 0) >= 1.5 * avg
        return SetupCandidate(strategy: .sweepReversal, dir: h.dir, evidence: [
            Evidence("سحب سيولة خلف \(h.level.name)", .location, true, required: true),
            Evidence("اندفاع حجم أثناء السحب", .flow, burst),
            Evidence("إغلاق دقيقة مؤكد", .structure, trigger1m(c, h.dir), required: true),
            flow(c, h.dir),
        ] + common(c, h.dir), structuralStop: h.extreme, reason: "سحب سيولة خلف \(h.level.name) عند \(c.symbol.text(c.symbol.price(h.level.price))) ثم عودة سريعة.")
    }

    static func vwap(_ c: StrategyContext) -> SetupCandidate? {
        guard let v = c.vwap, c.bars1.count >= 22 else { return nil }
        let last = c.bars1.suffix(2), prior = c.bars1.dropLast(2).suffix(20)
        for d in [Direction.long, .short] {
            let away = prior.filter { (Double($0.close) - v) * d.sign < 0 }.count
            guard away >= 15, let l = last.last, (Double(l.close) - v) * d.sign > 0 else { continue }
            let two = last.allSatisfy { (Double($0.close) - v) * d.sign > 0 }
            let ext = d == .long ? c.bars1.suffix(12).map(\.low).min()! : c.bars1.suffix(12).map(\.high).max()!
            return SetupCandidate(strategy: .vwapReclaim, dir: d, evidence: [
                Evidence("عودة السعر عبر VWAP", .location, true, required: true),
                Evidence("إغلاقان متتاليان بعد VWAP", .structure, two, required: true),
                flow(c, d),
                Evidence("ضغط 5 دقائق موافق", .flow, (c.share(c.p5, d) ?? 0) >= 0.52),
            ] + common(c, d), structuralStop: ext, reason: "استعادة VWAP عند \(c.symbol.text(v * c.symbol.tickSize)) بعد تداول طويل على الجانب الآخر.")
        }
        return nil
    }

    static func pullback(_ c: StrategyContext) -> SetupCandidate? {
        guard c.trend60 != 0, c.trend60 == c.trend15, c.bars5.count >= 21 else { return nil }
        let d: Direction = c.trend60 > 0 ? .long : .short
        let k = 2.0 / 21
        let ema = c.bars5.suffix(60).reduce(Double(c.bars5.suffix(60).first!.close)) { $0 + k * (Double($1.close) - $0) }
        let touch = c.bars1.suffix(5)
        let ext = d == .long ? touch.map(\.low).min()! : touch.map(\.high).max()!
        var ref = [("متوسط 20 على 5 دقائق", ema)]
        if let v = c.vwap { ref.append(("VWAP", v)) }
        if let p = c.profile { ref.append(("POC", Double(p.poc))) }
        guard let hit = ref.first(where: { abs(Double(ext) - $0.1) <= 0.3 * c.atr5 }) else { return nil }
        guard (Double(c.price) - hit.1) * d.sign > -0.3 * c.atr5 else { return nil }
        return SetupCandidate(strategy: .trendPullback, dir: d, evidence: [
            Evidence("تراجع إلى \(hit.0)", .location, true, required: true),
            Evidence("اتجاه الساعة و15 دقيقة متوافق", .context, true, required: true),
            Evidence("إغلاق دقيقة يستأنف الاتجاه", .structure, trigger1m(c, d), required: true),
            flow(c, d),
        ] + common(c, d), structuralStop: ext, reason: "تراجع إلى \(hit.0) ضمن اتجاه \(d == .long ? "صاعد" : "هابط") على الساعة و15 دقيقة.")
    }

    static func opening(_ c: StrategyContext) -> SetupCandidate? {
        guard let o = c.opening, c.now >= o.end, c.now - o.end <= 120 * 60 * nsPerSec, let b5 = c.bars5.last, b5.start >= o.end else { return nil }
        let d: Direction
        if b5.close > o.high { d = .long } else if b5.close < o.low { d = .short } else { return nil }
        let edge = d == .long ? o.high : o.low
        guard Double(c.price - edge) * d.sign > 0 else { return nil }
        let vols = c.bars5.suffix(21).dropLast().map { Double($0.volume) }
        let avg = vols.reduce(0, +) / Double(max(1, vols.count))
        return SetupCandidate(strategy: .openingRangeBreakout, dir: d, evidence: [
            Evidence("إغلاق 5 دقائق خارج نطاق الافتتاح", .structure, true, required: true),
            Evidence("السعر غير ممتد بعيداً عن النطاق", .location, Double(c.price - edge) * d.sign <= c.atr5, required: true),
            flow(c, d),
            Evidence("حجم أعلى من المتوسط", .flow, Double(b5.volume) >= 1.2 * avg),
        ] + common(c, d), structuralStop: (o.high + o.low) / 2, reason: "اختراق نطاق الافتتاح عند \(c.symbol.text(c.symbol.price(edge))) بإغلاق 5 دقائق.")
    }

    static func rejection(_ c: StrategyContext) -> SetupCandidate? {
        guard let b = c.bars5.last, b.high > b.low else { return nil }
        for l in c.levels where l.kind != 0 && l.id.hasPrefix("s:") {
            let touch = l.kind > 0 ? b.high : b.low
            guard Double(abs(touch - l.price)) <= 0.15 * c.atr5 else { continue }
            let d: Direction = l.kind > 0 ? .short : .long
            let wick = Double(l.kind > 0 ? b.high - max(b.open, b.close) : min(b.open, b.close) - b.low) / Double(b.high - b.low)
            return SetupCandidate(strategy: .sessionRejection, dir: d, evidence: [
                Evidence("ملامسة \(l.name)", .location, true, required: true),
                Evidence("ذيل رفض على شمعة 5 دقائق", .structure, wick >= 0.5, required: true),
                Evidence("ابتعاد السعر عن المستوى", .structure, Double(l.price - c.price) * Double(l.kind) > 0.1 * c.atr5, required: true),
                flow(c, d),
            ] + common(c, d), structuralStop: touch, reason: "رفض واضح عند \(l.name) \(c.symbol.text(c.symbol.price(l.price))) على شمعة 5 دقائق.")
        }
        return nil
    }
}

/// Decides whether a candidate may become a scenario. No engine alone can issue one.
public enum Supervisor {
    public enum Verdict { case active, incomplete, waiting }

    /// nil = rejected. The text explains the veto for the log.
    public static func build(_ cand: SetupCandidate, _ c: StrategyContext) -> (Scenario?, String?) {
        let d = cand.dir, sym = c.symbol
        let buffer = max(2, c.cfg.stopBufferATR * c.atr5)
        let stop = Int((Double(cand.structuralStop) - d.sign * buffer).rounded(d == .long ? .down : .up))
        // The entry zone reaches a quarter of a 1 minute ATR around the confirmed price.
        let half = max(1, Int((0.25 * c.atr1).rounded()))
        let lo = c.price - half, hi = c.price + half
        let worst = d == .long ? hi : lo
        let risk = Double(worst - stop) * d.sign
        guard risk > 0, Double(d == .long ? lo - stop : stop - hi) > 0 else { return (nil, "السعر أصبح عند منطقة الإلغاء") }
        guard risk <= c.cfg.maxStopATR * c.atr5 else { return (nil, "مسافة الإلغاء أكبر من الحد نسبة إلى التقلب") }
        let targets = self.targets(c, d, from: worst, minDistance: c.cfg.minRewardRisk * risk)
        guard !targets.isEmpty else { return (nil, "لا يوجد مستوى محسوب يصلح هدفاً على مسافة كافية") }

        // Material conflicts.
        if let opp = c.share(c.p5, d.opposite), opp >= c.cfg.pressureVeto { return (nil, "ضغط 5 دقائق معاكس") }
        let against = Int(d.sign) * -1
        if c.trend15 == against, c.trend60 == against, (c.efficiency ?? 0) >= 0.5 { return (nil, "اتجاه قوي معاكس على الساعة و15 دقيقة") }
        let wall = (d == .long ? c.sellLiq : c.buyLiq).first { l in
            let dist = (l.price - sym.price(worst)) * d.sign / sym.tickSize
            let own = (d == .long ? c.buyLiq : c.sellLiq).map(\.size).max() ?? 0
            return dist > 0 && dist < 0.5 * risk && l.size > 2 * max(1, own) && l.state != .pulling
        }
        if wall != nil { return (nil, "سيولة معاكسة كبيرة قبل الهدف") }

        let verdict: Verdict
        if cand.requiredMet && cand.groupsMet >= c.cfg.minEvidenceGroups { verdict = .active }
        else if cand.evidence.filter({ $0.required && $0.met }).count >= 2 { verdict = .incomplete }
        else { verdict = .waiting }
        let status: ScenarioStatus = verdict == .active ? .active : verdict == .incomplete ? .incomplete : .waiting
        let s = Scenario(id: "\(sym.rawValue)-\(cand.strategy.rawValue)-\(c.now / nsPerSec)", symbol: sym, strategy: cand.strategy, direction: d,
                         status: status, entryLow: sym.price(lo), entryHigh: sym.price(hi), invalidation: sym.price(stop), targets: targets,
                         reason: cand.reason, statusNote: nil, evidence: cand.evidence, newsWarning: nil, createdAt: c.now, updatedAt: c.now,
                         activatedAt: verdict == .active ? c.now : nil, sessionID: nil, trending: (c.efficiency ?? 0) >= 0.35)
        return (s, nil)
    }

    /// Targets are existing computed levels only. No level at a sufficient distance means no scenario.
    static func targets(_ c: StrategyContext, _ d: Direction, from: Int, minDistance: Double) -> [PriceTarget] {
        var pool: [(Int, String)] = c.levels.map { ($0.price, $0.name) }
        if let v = c.vwap { pool.append((Int(v.rounded()), "VWAP")) }
        if let p = c.profile { pool += [(p.poc, "POC"), (p.vah, "VAH"), (p.val, "VAL")] }
        for l in (d == .long ? c.sellLiq : c.buyLiq) where l.state != .pulling { pool.append((c.symbol.ticks(l.price), "سيولة \(l.size) عقد")) }
        let maxD = 6 * c.atr5
        var out: [PriceTarget] = [], lastP: Int?
        for (p, n) in pool.sorted(by: { Double($0.0 - $1.0) * d.sign < 0 }) {
            let dist = Double(p - from) * d.sign
            guard dist >= minDistance, dist <= maxD else { continue }
            if let l = lastP, Double(abs(p - l)) < 0.25 * c.atr5 { continue }
            out.append(PriceTarget(price: c.symbol.price(p), basis: n)); lastP = p
            if out.count == 3 { break }
        }
        return out
    }
}
