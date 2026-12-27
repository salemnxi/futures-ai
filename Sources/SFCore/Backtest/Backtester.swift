import Foundation

public struct SimTrade: Codable, Sendable {
    public var strategy: StrategyID, direction: Direction, date: String, session: String, trending: Bool, nearNews: Bool
    public var entryTs: Int64, exitTs: Int64, entry: Double, exit: Double
    public var outcome: String // target, stop, time
    /// Net result in multiples of the initial risk, after commission and slippage.
    public var r: Double
    public var netUSD: Double
    public var minutes: Double { Double(exitTs - entryTs) / 60e9 }
}
public struct Stats: Codable, Sendable, Identifiable {
    public var id: String
    public var n: Int
    public var targetFirst: Int
    public var hitRate: Double?
    public var hitLow: Double?, hitHigh: Double?
    public var meanR: Double?
    public var meanUSD: Double?
    public var medianMinutes: Double?
    public var maxDrawdownR: Double?
    public var sufficient: Bool
}
public struct BacktestReport: Codable, Sendable, Identifiable {
    public var id: String
    public var symbol: Symbol, dataset: String, kind: DataKind, createdAt: Int64
    public var firstDate: String, lastDate: String
    public var calibrationDays: Int, embargoDays: Int, testDays: Int
    public var config: EngineConfig
    public var calibrated: Bool
    public var hadBook: Bool
    public var trades: Int, missedEntries: Int, rejectedPrices: Int
    public var overall: Stats
    public var byStrategy: [Stats], bySession: [Stats], byRegime: [Stats], byNews: [Stats]
    public var notes: [String]
    /// Performance numbers may be shown only for historical exchange data with a large enough unseen sample.
    public var displayable: Bool { kind == .historical && overall.sufficient }
}

/// Gate between raw results and anything shown to the user.
public enum StatisticalValidation {
    public static let minSample = 100
    public static func wilson(_ k: Int, _ n: Int, z: Double = 1.96) -> (Double, Double)? {
        guard n > 0 else { return nil }
        let p = Double(k) / Double(n), m = Double(n), d = 1 + z * z / m
        let c = (p + z * z / (2 * m)) / d, h = z / d * (p * (1 - p) / m + z * z / (4 * m * m)).squareRoot()
        return (max(0, c - h), min(1, c + h))
    }
    public static func stats(_ id: String, _ t: [SimTrade]) -> Stats {
        let n = t.count, k = t.filter { $0.outcome == "target" }.count, w = wilson(k, n)
        var eq = 0.0, peak = 0.0, dd = 0.0
        for x in t.sorted(by: { $0.exitTs < $1.exitTs }) { eq += x.r; peak = max(peak, eq); dd = max(dd, peak - eq) }
        let m = t.map(\.minutes).sorted()
        return Stats(id: id, n: n, targetFirst: k, hitRate: n > 0 ? Double(k) / Double(n) : nil, hitLow: w?.0, hitHigh: w?.1,
                     meanR: n > 0 ? t.reduce(0) { $0 + $1.r } / Double(n) : nil, meanUSD: n > 0 ? t.reduce(0) { $0 + $1.netUSD } / Double(n) : nil,
                     medianMinutes: n > 0 ? m[n / 2] : nil, maxDrawdownR: n > 0 ? dd : nil, sufficient: n >= minSample)
    }
}

public enum DataSet {
    case dbn([URL])
    case simulated(days: Int, seed: UInt64, start: Int64, trends: Bool)
    var kind: DataKind { if case .dbn = self { return .historical }; return .simulated }
    var name: String { switch self { case .dbn(let u): return u.map(\.lastPathComponent).joined(separator: ", "); case .simulated(let d, let s, _, let t): return "simulated \(d)d seed \(s)\(t ? "" : " random walk")" } }
}

public final class Backtester {
    public let symbol: Symbol
    public var data: DataSet
    public var news: [NewsItem] = []
    /// Reaction time of a person placing the order by hand.
    public var entryDelaySec: Double = 3
    public init(symbol: Symbol, data: DataSet) { self.symbol = symbol; self.data = data }

    public struct RunResult { public var trades: [SimTrade] = []; public var dates: [String] = []; public var missed = 0; public var rejected = 0; public var events = 0; public var hadBook = false }

    /// Feeds events in time order. Files must be passed in chronological order.
    func stream(_ body: ([MarketEvent]) -> Void) throws -> Int {
        switch data {
        case .simulated(let days, let seed, let start, let trends):
            let m = SimMarket(symbol, seed: seed, trends: trends)
            body(m.snapshot(ts: start))
            var batch: [MarketEvent] = []
            for s in 0..<(days * 86400) {
                let ts = start + Int64(s + 1) * nsPerSec
                guard CMECalendar.state(ts).isTrading else { continue }
                batch += m.step(ts: ts, dt: 1)
                if batch.count > 20000 { body(batch); batch.removeAll(keepingCapacity: true) }
            }
            body(batch); return 0
        case .dbn(let urls):
            var rejected = 0
            for u in urls {
                var hasTrades = false
                // A file holds one schema. Look at the first records to learn which.
                try Self.read(u) { recs in for (_, r) in recs { if case .trade = r { hasTrades = true } }; return false }
                var conv = DBNConverter(symbol: symbol, tradesFromMBO: !hasTrades), inst: UInt32?, last: Int64 = 0, bad = false
                try Self.read(u) { recs in
                    var out: [MarketEvent] = []; out.reserveCapacity(recs.count)
                    for (id, r) in recs {
                        guard let e = conv.convert(r, received: nil) else { continue }
                        if inst == nil { inst = id }
                        // One contract per file: mixing expiries would create false price jumps.
                        if id != inst { bad = true; continue }
                        if !e.snapshot { last = max(last, e.ts) }
                        out.append(e)
                    }
                    body(out); return true
                }
                if bad { throw NSError(domain: "Backtest", code: 2, userInfo: [NSLocalizedDescriptionKey: "الملف \(u.lastPathComponent) يحتوي أكثر من عقد. اطلب عقداً واحداً لكل ملف."]) }
                rejected += conv.rejected
            }
            return rejected
        }
    }
    static func read(_ u: URL, _ body: ([(UInt32, DBNDecoder.Record)]) -> Bool) throws {
        let h = try FileHandle(forReadingFrom: u); defer { try? h.close() }
        var d = DBNDecoder()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty {
            var recs: [(UInt32, DBNDecoder.Record)] = []
            d.feed(chunk); try d.drain { recs.append(($0, $1)) }
            if !recs.isEmpty, !body(recs) { return }
        }
    }

    public func run(_ cfg0: EngineConfig, progress: ((String) -> Void)? = nil) throws -> RunResult {
        var res = RunResult()
        var cfg = cfg0
        if case .dbn(let u) = data {
            var mbo = false
            if let f = u.first { try Self.read(f) { r in mbo = r.contains { if case .mbo = $0.1 { return true }; return false }; return false } }
            cfg.requireBook = mbo; res.hadBook = mbo
        } else { res.hadBook = true }
        let eng = MarketEngine(symbol: symbol, config: cfg)
        eng.setSource(SourceInfo(provider: data.name, contract: symbol.rawValue, kind: data.kind, hasMBO: res.hadBook))
        eng.news = news; eng.newsConnected = !news.isEmpty

        struct Open { var s: Scenario; var signalTs: Int64; var entry: Double?; var entryTs: Int64 = 0; var date = ""; var dayEnd: Int64 = .max }
        var open: Open?
        let sym = symbol, slip = Double(cfg.slippageTicks) * symbol.tickSize, delay = Int64(entryDelaySec * 1e9)
        eng.onScenario = { s in if s.status == .active, open == nil { open = Open(s: s, signalTs: s.updatedAt) } }

        func finish(_ o: Open, _ px: Double, _ ts: Int64, _ outcome: String) {
            let d = o.s.direction.sign, risk = abs(o.entry! - o.s.invalidation)
            let usd = (px - o.entry!) * d * sym.pointValue - 2 * cfg.commissionPerSide
            let near = news.contains { $0.impact == 1 && abs($0.time - o.entryTs) < 30 * 60 * nsPerSec }
            res.trades.append(SimTrade(strategy: o.s.strategy, direction: o.s.direction, date: o.date, session: o.s.sessionID ?? "other", trending: o.s.trending, nearNews: near,
                                       entryTs: o.entryTs, exitTs: ts, entry: o.entry!, exit: px, outcome: outcome, r: usd / (risk * sym.pointValue), netUSD: usd))
        }
        var lastDate = "", lastHour: Int64 = -1
        res.rejected = try stream { events in
            for e in events {
                res.events += 1
                // Orders see the trade before the engine does, so a signal can never use the trade that fills it.
                if case .trade(let pt, _, _) = e.kind {
                    let h = e.ts / (3600 * nsPerSec)
                    if h != lastHour { lastHour = h; let d = CMECalendar.tradeDate(e.ts); if d != lastDate { lastDate = d; res.dates.append(d); progress?(d) } }
                    if var o = open {
                        let p = sym.price(pt), d = o.s.direction.sign
                        if o.entry == nil {
                            if e.ts - o.signalTs >= delay {
                                let inZone = p >= o.s.entryLow - sym.tickSize / 2 && p <= o.s.entryHigh + sym.tickSize / 2
                                if (p - o.s.invalidation) * d <= 0 || e.ts - o.signalTs > Int64(cfg.setupExpiryMinutes) * 60 * nsPerSec { res.missed += 1; open = nil }
                                else if inZone { o.entry = p + d * slip; o.entryTs = e.ts; o.date = lastDate; o.dayEnd = SessionDef.fullDay.window(containing: e.ts)?.end ?? .max; open = o }
                            }
                        } else if let t = o.s.targets.first?.price {
                            if (p - o.s.invalidation) * d <= 0 { finish(o, p - d * slip, e.ts, "stop"); open = nil }
                            // A limit at the target counts as filled only after price trades through it.
                            else if (p - t) * d >= sym.tickSize * 0.5 { finish(o, t, e.ts, "target"); open = nil }
                            else if e.ts - o.entryTs > Int64(cfg.maxScenarioMinutes) * 60 * nsPerSec || e.ts >= o.dayEnd - 60 * nsPerSec { finish(o, p - d * slip, e.ts, "time"); open = nil }
                        }
                    }
                }
                eng.process(e)
            }
        }
        return res
    }

    /// Chooses thresholds on the first 60% of days, skips one day, reports only on the remaining days.
    public func report(base: EngineConfig, calibrate: Bool, progress: ((String) -> Void)? = nil) throws -> (BacktestReport, [SimTrade]) {
        var best = base, res = try run(base, progress: progress)
        let dates = res.dates, cut = Int(Double(dates.count) * 0.6)
        let calib = Set(dates.prefix(cut)), test = Set(dates.dropFirst(cut + 1))
        var notes: [String] = [], did = false
        if calibrate, dates.count >= 10 {
            func score(_ t: [SimTrade]) -> Double? { let c = t.filter { calib.contains($0.date) }; return c.count >= 30 ? c.reduce(0) { $0 + $1.r } / Double(c.count) : nil }
            var bestScore = score(res.trades)
            for g in [3, 4] { for pc in [0.52, 0.55, 0.60] { for ab in [3.0, 5.0] {
                var c = base; c.minEvidenceGroups = g; c.pressureConfirm = pc; c.absorptionVolumeMultiple = ab
                if c == base { continue }
                let r = try run(c)
                if let s = score(r.trades), s > (bestScore ?? -.infinity) { bestScore = s; best = c; res = r }
            } } }
            did = bestScore != nil
            if did { best.calibratedFrom = "\(data.name), \(dates.first!) - \(dates[cut - 1])" } else { notes.append("عينة المعايرة أقل من 30 صفقة، استُخدمت القيم الافتراضية") }
        }
        if dates.count < 3 { notes.append("عدد الأيام لا يسمح بفصل المعايرة عن الاختبار") }
        let t = res.trades.filter { test.contains($0.date) }
        if data.kind == .simulated { notes.append("بيانات محاكاة: النتائج تختبر عمل البرنامج ولا تدل على أداء في السوق") }
        if !res.hadBook { notes.append("ملف صفقات دون عمق سوق: أدلة السيولة غير متاحة") }
        if news.isEmpty { notes.append("لم يُقدَّم تقويم أخبار، لذلك لا يُفصل الأداء أثناء الأخبار") }
        if t.count < StatisticalValidation.minSample { notes.append("عينة الاختبار \(t.count) صفقة، والحد الأدنى \(StatisticalValidation.minSample)") }
        func group(_ k: (SimTrade) -> String) -> [Stats] { Dictionary(grouping: t, by: k).map { StatisticalValidation.stats($0.key, $0.value) }.sorted { $0.id < $1.id } }
        let rep = BacktestReport(id: "\(symbol.rawValue)-\(nowNs() / nsPerSec)", symbol: symbol, dataset: data.name, kind: data.kind, createdAt: nowNs(), firstDate: dates.first ?? "", lastDate: dates.last ?? "",
            calibrationDays: calib.count, embargoDays: dates.count > cut ? 1 : 0, testDays: test.count, config: best, calibrated: did, hadBook: res.hadBook,
            trades: t.count, missedEntries: res.missed, rejectedPrices: res.rejected, overall: StatisticalValidation.stats("all", t),
            byStrategy: group { $0.strategy.rawValue }, bySession: group { $0.session }, byRegime: group { $0.trending ? "trend" : "range" }, byNews: news.isEmpty ? [] : group { $0.nearNews ? "news" : "quiet" }, notes: notes)
        return (rep, res.trades)
    }
    public static func save(_ r: BacktestReport) throws -> URL {
        try FileManager.default.createDirectory(at: AppPaths.backtests, withIntermediateDirectories: true)
        let u = AppPaths.backtests.appendingPathComponent(r.id + ".json"), e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(r).write(to: u); return u
    }
    public static func loadAll() -> [BacktestReport] {
        ((try? FileManager.default.contentsOfDirectory(at: AppPaths.backtests, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(BacktestReport.self, from: Data(contentsOf: $0)) }.sorted { $0.createdAt > $1.createdAt }
    }
}
