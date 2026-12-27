import Foundation

public enum AlertKind: String, Codable, CaseIterable, Sendable {
    case scenarioReady, scenarioChanged, entryZone, pressureShift, liquidityNear, sessionBreak, news, dataLoss
    public var nameAr: String {
        switch self {
        case .scenarioReady: return "اكتمال شروط سيناريو"
        case .scenarioChanged: return "تغير حالة السيناريو"
        case .entryZone: return "وصول السعر إلى منطقة محتملة"
        case .pressureShift: return "تغير ملحوظ في الضغط"
        case .liquidityNear: return "اقتراب من سيولة مهمة"
        case .sessionBreak: return "قمة أو قاع جلسة"
        case .news: return "خبر اقتصادي مهم"
        case .dataLoss: return "انقطاع البيانات"
        }
    }
}
public struct AlertEvent: Sendable {
    public var kind: AlertKind, key: String, title: String, body: String, ts: Int64, symbol: Symbol?
    public init(kind: AlertKind, key: String, title: String, body: String, ts: Int64, symbol: Symbol?) {
        self.kind = kind; self.key = key; self.title = title; self.body = body; self.ts = ts; self.symbol = symbol
    }
}

/// All analysis for one instrument. Single threaded and deterministic: the same events give the same output,
/// live, in replay and in back tests.
public final class MarketEngine {
    public let symbol: Symbol
    public var cfg: EngineConfig
    public private(set) var source: SourceInfo?
    public var news: [NewsItem] = []
    public var newsConnected = false
    public var intermarket: [RelatedMarket] = []

    public var onScenario: ((Scenario) -> Void)?
    public var onAlert: ((AlertEvent) -> Void)?
    public var onLog: ((String) -> Void)?

    public let book = OrderBook()
    public private(set) var pressure = PressureEngine()
    public private(set) var profile = VolumeProfileEngine()
    public let sessions: SessionEngine
    let absorption = AbsorptionEngine(), iceberg = IcebergEngine(), liquidity = LiquidityEngine(), watcher = LevelWatcher()
    public let b1 = BarSeries(seconds: 60, footprint: true), b2 = BarSeries(seconds: 120), b5 = BarSeries(seconds: 300)
    public let b15 = BarSeries(seconds: 900), b30 = BarSeries(seconds: 1800), b60 = BarSeries(seconds: 3600)

    public private(set) var now: Int64 = 0
    public private(set) var lastTrade: (ts: Int64, price: Int)?
    public private(set) var lastEventTs: Int64 = 0
    public private(set) var lastRecv: Int64 = 0
    private var firstTradeTs: Int64?
    private var cvd = 0
    private var settlement: Int?
    private var backfilling = false
    private var bookGap: String?
    private var crossedSince: Int64?
    private var lastSec: Int64 = 0
    private var lagWindow: [(sec: Int64, lag: Int64)] = []
    private var lastLag: Int64?
    private var dayStart: Int64 = 0
    private var marks = FlowSnapshot()
    private var opening: (day: String, start: Int64, end: Int64, high: Int, low: Int)?
    private var openingCheck: Int64 = 0
    private var bookShares: [(sec: Int64, share: Double)] = []
    private var bookNow: (bid: Int, ask: Int, ticks: Int)?
    public private(set) var scenario: Scenario?
    private var scenarioClosedAt: Int64?
    private var zones: [Direction: EntryZone] = [:]
    private var zoneEnded: [Direction: Int64] = [:]
    private var pressureSide = 0
    private var lastStale = false
    private var cachedArea: (poc: Int, vah: Int, val: Int)?
    private var recentCloses: [String: Int64] = [:]

    public init(symbol: Symbol, config: EngineConfig? = nil, sessions defs: [SessionDef] = SessionDef.defaults) {
        self.symbol = symbol; self.cfg = config ?? .defaults(symbol); self.sessions = SessionEngine(defs: defs)
    }

    /// A new contract makes old prices incomparable, so the caller must create a new engine for it.
    public func setSource(_ s: SourceInfo) { source = s }

    // MARK: events

    public func process(_ events: [MarketEvent]) { for e in events { process(e) } }

    public func process(_ e: MarketEvent) {
        lastRecv = max(lastRecv, e.recv)
        switch e.kind {
        case .trade(let p, let size, let agg):
            guard size > 0 else { return }
            advance(to: e.ts)
            lastEventTs = max(lastEventTs, e.ts)
            trade(ts: max(e.ts, now), price: p, size: size, agg: agg)
            noteLag(e)
        case .order(let a, let id, let side, let p, let size):
            if a == .cancel { iceberg.remove(id: id) }
            book.apply(a, id: id, side: side, price: p, size: size)
            bookEvent(e)
        case .fill(let id, let p, let size):
            if let h = iceberg.fill(id: id, size: size, order: book.orders[id]) {
                add(&marks.icebergs, FlowMark(price: symbol.price(p), size: h.executed, direction: h.side == .bid ? .long : .short, ts: e.ts, estimated: false,
                                              note: "نُفّذ \(h.executed) مقابل \(h.shown) ظاهر لنفس الأمر"))
            }
        case .level(let side, let p, let size):
            book.set(side, price: p, size: size); bookEvent(e)
        case .clearBook:
            book.clear(); iceberg.clear(); liquidity.clear()
        case .settlement(let p): settlement = p
        case .gap(let why):
            bookGap = why; sessions.markGap(max(now, e.ts)); onLog?("\(symbol.rawValue): فقد بيانات: \(why)")
        case .backfill(let on): backfilling = on
        case .heartbeat: advance(to: e.ts)
        }
        if e.snapshot && e.last && !book.isEmpty { bookGap = nil }
    }

    private func bookEvent(_ e: MarketEvent) {
        if e.snapshot || backfilling { return }
        lastEventTs = max(lastEventTs, e.ts)
        advance(to: e.ts)
        if e.last {
            if book.isCrossed { if crossedSince == nil { crossedSince = e.ts } } else { crossedSince = nil }
            noteLag(e)
        }
    }
    private func noteLag(_ e: MarketEvent) {
        let lag = e.recv - e.ts
        lastLag = lag
        let sec = e.recv / nsPerSec
        if let l = lagWindow.last, l.sec == sec { lagWindow[lagWindow.count - 1].lag = min(l.lag, lag) }
        else { lagWindow.append((sec, lag)); if lagWindow.count > 60 { lagWindow.removeFirst() } }
    }
    /// Smallest receive lag of the last minute: clock difference plus minimum transport time.
    public var clockOffset: Int64 {
        guard let m = lagWindow.map(\.lag).min(), abs(m) < 60 * nsPerSec else { return 0 }
        return -m
    }

    private func advance(to ts: Int64) {
        guard ts > now else { return }
        now = ts
        let sec = ts / nsPerSec
        guard sec > lastSec else { return }
        lastSec = sec
        let start = sec * nsPerSec
        for s in [b2, b5, b15, b30, b60] { s.advance(to: start) }
        let minuteClosed = b1.advance(to: start)
        everySecond()
        if minuteClosed { everyMinute() }
    }

    private func trade(ts: Int64, price p: Int, size: Int, agg: Aggressor) {
        if firstTradeTs == nil { firstTradeTs = ts }
        if let w = SessionDef.fullDay.fastDayStart(ts, cached: dayStart), w != dayStart { dayStart = w; profile.reset(); cachedArea = nil }
        cvd += agg == .buy ? size : agg == .sell ? -size : 0
        lastTrade = (ts, p)
        pressure.add(ts: ts, size: size, aggressor: agg)
        profile.add(price: p, size: size)
        for s in [b1, b2, b5, b15, b30, b60] { s.add(ts: ts, price: p, size: size, aggressor: agg, cvd: cvd) }
        absorption.add(ts: ts, price: p, size: size, aggressor: agg)
        liquidity.trade(ts: ts, price: p, size: size)
        let atr = TAcache5
        watcher.trade(ts: ts, price: p, size: size, returnSec: cfg.sweepReturnSec, maxDepth: max(4, Int(1.5 * (atr ?? 20))))
        updateOpening(ts, p)
        if source?.hasMBO != true, agg != .unknown {
            let side: Side = agg == .buy ? .ask : .bid
            if let shown = book.level(side, p)?.size, let h = iceberg.levelTrade(ts: ts, price: p, size: size, shown: shown) {
                add(&marks.icebergs, FlowMark(price: symbol.price(p), size: h.executed, direction: side == .bid ? .long : .short, ts: ts, estimated: true,
                                              note: "تقدير: نُفّذ \(h.executed) مقابل أقصى ظاهر \(h.shown)"))
            }
        }
        for ev in sessions.trade(ts: ts, price: p, tolerance: max(3, Int(0.25 * (atr ?? 12)))) { sessionAlert(ev, ts) }
        trackScenario(ts, p)
        trackZones(ts, p)
    }
    private var TAcache5: Double?
    private var TAcache1: Double?
    private func add(_ a: inout [FlowMark], _ m: FlowMark) { a.append(m); if a.count > 20 { a.removeFirst() } }

    private func updateOpening(_ ts: Int64, _ p: Int) {
        if let o = opening, ts < o.start + 20 * 3600 * nsPerSec {
            if ts >= o.start, ts < o.end { opening!.high = o.high == .min ? p : max(o.high, p); opening!.low = o.low == .max ? p : min(o.low, p) }
            return
        }
        // Outside the opening window: look again once a minute, not on every trade.
        guard ts >= openingCheck else { return }
        openingCheck = ts - ts % (60 * nsPerSec) + 60 * nsPerSec
        let st = symbol.openingRangeStartNY
        let def = SessionDef(id: "or", nameAr: "", tz: "America/New_York", startMin: st, endMin: st + 6 * 60)
        guard let w = def.window(containing: ts) else { return }
        let end = w.start + Int64(cfg.openingRangeMinutes) * 60 * nsPerSec
        // Joined after the range began: it cannot be known, so it stays empty.
        let known = (firstTradeTs ?? ts) <= w.start
        opening = (CMECalendar.tradeDate(ts), w.start, end, .min, .max)
        if known, ts < end { opening!.high = p; opening!.low = p }
    }

    // MARK: periodic work

    private func everySecond() {
        guard !backfilling else { return }
        if !book.isEmpty { liquidity.sample(book, now: now) }
        sampleBook()
        let med = medianLevelVolume
        for a in absorption.detect(now: now, windowSec: cfg.absorptionWindowSec, multiple: cfg.absorptionVolumeMultiple, baseline: med) {
            add(&marks.absorptions, FlowMark(price: symbol.price(a.price), size: a.size, direction: a.dir, ts: now, estimated: true,
                                             note: a.dir == .long ? "بيع عدواني لم يدفع السعر أسفل المستوى" : "شراء عدواني لم يدفع السعر أعلى المستوى"))
        }
        checkPressureShift()
        checkLiquidityNear()
        if let s = scenario, s.status == .waiting || s.status == .incomplete || s.status == .active, !quality(at: now).ok {
            close(s, .cancelled, "توقفت البيانات أو نقصت")
        }
    }
    private var medianLevelVolume: Double?
    /// Counts both sides over the same distance: twice the 5 minute ATR, or less when one side of the received depth is shorter.
    private func sampleBook() {
        bookNow = nil
        guard bookGap == nil, let b = book.bestBid, let a = book.bestAsk, a > b, let atr = TAcache5, let lo = book.bids.keys.min(), let hi = book.asks.keys.max() else { bookShares.removeAll(); return }
        let n = min(max(4, Int(2 * atr)), b - lo + 1, hi - a + 1)
        var bs = 0, sz = 0
        for i in 0..<n { bs += book.bids[b - i]?.size ?? 0; sz += book.asks[a + i]?.size ?? 0 }
        guard bs + sz > 0 else { return }
        bookNow = (bs, sz, n)
        bookShares.append((now / nsPerSec, Double(bs) / Double(bs + sz)))
        if bookShares.count > 90 { bookShares.removeFirst(bookShares.count - 75) }
    }
    private func bookPressure() -> BookPressure? {
        guard let x = bookNow else { return nil }
        let s = now / nsPerSec
        func avg(_ r: ClosedRange<Int64>) -> Double? { let v = bookShares.filter { r.contains($0.sec) }.map(\.share); return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        guard let cur = avg((s - 9)...s) else { return nil }
        return BookPressure(bid: x.bid, ask: x.ask, range: symbol.price(x.ticks), buyShare: cur, before: avg((s - 69)...(s - 60)))
    }

    private func everyMinute() {
        TAcache5 = TA.atr(b5.closed); TAcache1 = TA.atr(b1.closed)
        cachedArea = profile.valueArea()
        let v = b1.closed.suffix(30).compactMap { b -> Double? in b.footprint.isEmpty ? nil : Double(b.volume) / Double(b.footprint.count) }.sorted()
        medianLevelVolume = v.count >= 15 ? v[v.count / 2] : nil
        updateLevels()
        if let b = b1.closed.last {
            watcher.close(b, endTs: b.start + 60 * nsPerSec, maxMinutes: cfg.failedBreakoutMinutes)
            marks.delta1m = b.delta
            let st = FootprintEngine.stacked(b, ratio: cfg.stackedImbalanceRatio, count: cfg.stackedImbalanceCount, minVolume: max(5, Int(medianLevelVolume ?? 5)))
            marks.stackedBuy = st.buy.map(symbol.price); marks.stackedSell = st.sell.map(symbol.price)
        }
        marks.sweeps = watcher.sweeps.suffix(8).map { FlowMark(price: symbol.price($0.extreme), size: 0, direction: $0.dir, ts: $0.ts, estimated: false, note: "سحب خلف \($0.level.name)") }
        divergence()
        if !backfilling { evaluate(); updateZones() }
    }

    private func divergence() {
        let s = TA.swings(b5.closed, lookback: 48)
        let h = s.filter(\.isHigh).suffix(2), l = s.filter { !$0.isHigh }.suffix(2)
        func push(_ x: TA.Swing, _ d: Direction, _ note: String) {
            if !marks.divergences.contains(where: { $0.ts == x.ts && $0.direction == d }) {
                add(&marks.divergences, FlowMark(price: symbol.price(x.price), size: 0, direction: d, ts: x.ts, estimated: false, note: note))
            }
        }
        if h.count == 2, let a = h.first, let b = h.last, b.price > a.price, b.cvd < a.cvd { push(b, .short, "قمة أعلى مع دلتا تراكمية أقل") }
        if l.count == 2, let a = l.first, let b = l.last, b.price < a.price, b.cvd > a.cvd { push(b, .long, "قاع أدنى مع دلتا تراكمية أعلى") }
    }

    private func updateLevels() {
        var out: [RefLevel] = []
        for d in sessions.defs {
            guard let r = sessions.finished(d.id, now: now), r.complete, CMECalendar.tradingHours(from: r.end, to: now) < 26 else { continue }
            let n = d.id == "day" ? "اليوم السابق" : "جلسة \(d.nameAr)"
            out.append(RefLevel(id: "s:\(d.id):h", name: "قمة \(n)", price: r.high, kind: 1))
            out.append(RefLevel(id: "s:\(d.id):l", name: "قاع \(n)", price: r.low, kind: -1))
        }
        if let w = sessions.finished("week", now: now), w.complete {
            out.append(RefLevel(id: "s:week:h", name: "قمة الأسبوع السابق", price: w.high, kind: 1))
            out.append(RefLevel(id: "s:week:l", name: "قاع الأسبوع السابق", price: w.low, kind: -1))
        }
        let sw = TA.swings(b15.closed, lookback: 60)
        if let h = sw.last(where: \.isHigh) { out.append(RefLevel(id: "sw:h", name: "قمة 15 دقيقة", price: h.price, kind: 1)) }
        if let l = sw.last(where: { !$0.isHigh }) { out.append(RefLevel(id: "sw:l", name: "قاع 15 دقيقة", price: l.price, kind: -1)) }
        watcher.set(out)
    }

    // MARK: quality

    public func quality(at t: Int64, wallClock: Int64? = nil) -> DataQuality {
        var r: [String] = []
        let recvNow = wallClock ?? lastRecv
        if source == nil || lastRecv == 0 { r.append("لا توجد بيانات") }
        else if Double(recvNow - lastRecv) / 1e9 > cfg.staleAfterSec { r.append("انقطعت البيانات منذ \(Int((recvNow - lastRecv) / nsPerSec)) ثانية") }
        if source?.kind == .delayed { r.append("بيانات متأخرة") }
        if backfilling { r.append("جارٍ تحميل بيانات اليوم") }
        else if source?.kind == .live, let l = lastLag, Double(l) / 1e9 > cfg.maxLatencySec { r.append("تأخر البيانات \(Int(l / nsPerSec)) ثانية") }
        if cfg.requireBook, lastRecv > 0 {
            if book.isEmpty { r.append("عمق السوق غير متاح") }
            if let g = bookGap { r.append("دفتر الأوامر ناقص: \(g)") }
            if let c = crossedSince, t - c > 2 * nsPerSec { r.append("دفتر الأوامر غير متسق") }
        }
        if let f = firstTradeTs { let m = Int((t - f) / (60 * nsPerSec)); if m < cfg.minHistoryMinutes { r.append("السجل \(m) من \(cfg.minHistoryMinutes) دقيقة") } }
        else if lastRecv > 0 { r.append("لا توجد صفقات بعد") }
        return DataQuality(ok: r.isEmpty, reasons: r, latencyMs: source?.kind == .live ? lastLag.map { Double($0) / 1e6 } : nil, lastEvent: lastEventTs, lastRecv: lastRecv)
    }

    // MARK: scenarios

    func newsBlock(_ t: Int64) -> NewsItem? {
        news.first { n in
            n.isCalendar && n.impact == 1 && t >= n.time - Int64(cfg.newsBlockBeforeMin * 60) * nsPerSec && t <= n.time + Int64(cfg.newsBlockAfterMin * 60) * nsPerSec
        }
    }
    private func separation() -> Int { max(2, Int((0.1 * (TAcache5 ?? 20)).rounded())) }

    func context() -> StrategyContext? {
        guard let p = lastTrade?.price, let a1 = TAcache1, let a5 = TAcache5, a1 > 0, a5 > 0 else { return nil }
        let ref = symbol.price(p), sep = separation()
        var op: (high: Int, low: Int, end: Int64)?
        if let o = opening, o.high != .min { op = (o.high, o.low, o.end) }
        return StrategyContext(symbol: symbol, cfg: cfg, now: now, price: p, bars1: Array(b1.closed.suffix(120)), bars5: Array(b5.closed.suffix(100)), bars15: Array(b15.closed.suffix(100)), bars60: Array(b60.closed.suffix(100)),
            atr1: a1, atr5: a5, trend15: TA.trend(b15.closed), trend60: TA.trend(b60.closed), efficiency: TA.efficiency(b5.closed),
            vwap: profile.vwap, profile: cachedArea, levels: watcher.levels, p1: pressure.window(1, now: now), p5: pressure.window(5, now: now),
            sellLiq: book.isEmpty ? [] : liquidity.strongest(book, side: .ask, symbol: symbol, reference: ref, now: now, separation: sep),
            buyLiq: book.isEmpty ? [] : liquidity.strongest(book, side: .bid, symbol: symbol, reference: ref, now: now, separation: sep),
            absorptions: marks.absorptions, icebergs: marks.icebergs, divergences: marks.divergences, sweeps: watcher.sweeps, failed: watcher.failed, opening: op,
            stacked: (marks.stackedBuy.map(symbol.ticks), marks.stackedSell.map(symbol.ticks)))
    }

    private func evaluate() {
        if scenario?.status == .active { return }
        guard quality(at: now).ok, newsBlock(now) == nil, let c = context() else { return }
        // A trade needs at least ten minutes, so none starts just before the exchange day ends.
        if let d = sessions.running("day", now: now), d.end - now < 15 * 60 * nsPerSec { return }
        var best: (Scenario, Int)?
        for id in StrategyID.allCases where cfg.enabled.contains(id) {
            // One shot per idea: the same model waits before it can fire again.
            if let t = recentCloses[id.rawValue], now - t < 15 * 60 * nsPerSec { continue }
            guard let cand = Strategies.evaluate(id, c) else { continue }
            let (s, veto) = Supervisor.build(cand, c)
            guard let s else { if cand.requiredMet, let v = veto { onLog?("\(symbol.rawValue) \(id.nameAr): رُفض، \(v)") }; continue }
            let rank = (s.status == .active ? 100 : s.status == .incomplete ? 50 : 0) + cand.groupsMet * 5 + cand.evidence.filter(\.met).count
            if best == nil || rank > best!.1 { best = (s, rank) }
        }
        guard var (s, _) = best else {
            if let o = scenario, o.status == .waiting || o.status == .incomplete, now - o.updatedAt > Int64(cfg.setupExpiryMinutes) * 60 * nsPerSec { close(o, .cancelled, "انتهت المهلة دون تأكيد") }
            return
        }
        s.sessionID = ["newyork", "london", "asia"].first { sessions.running($0, now: now) != nil }
        s.newsWarning = warning(now)
        if let o = scenario, o.strategy == s.strategy, o.direction == s.direction, o.status == .waiting || o.status == .incomplete {
            s.id = o.id; s.createdAt = o.createdAt
        }
        let changed = scenario?.id != s.id || scenario?.status != s.status
        scenario = s; scenarioClosedAt = nil
        if changed {
            onScenario?(s)
            if s.status == .active {
                onAlert?(AlertEvent(kind: .scenarioReady, key: s.id, title: "\(symbol.nameAr): سيناريو \(s.direction.nameAr)", body: "\(s.strategy.nameAr). الدخول \(symbol.text(s.entryLow)) إلى \(symbol.text(s.entryHigh))، الإلغاء \(symbol.text(s.invalidation)).", ts: now, symbol: symbol))
            }
        }
    }
    func warning(_ t: Int64) -> String? {
        if let n = news.filter({ $0.isCalendar && $0.impact == 1 && $0.time > t && $0.time - t < 60 * 60 * nsPerSec }).min(by: { $0.time < $1.time }) {
            return "\(n.title) بعد \((n.time - t) / (60 * nsPerSec)) دقيقة"
        }
        return newsConnected ? nil : "لا يوجد مصدر أخبار متصل"
    }

    private func trackScenario(_ ts: Int64, _ p: Int) {
        guard let s = scenario, s.status != .cancelled, s.status != .completed else { return }
        let d = s.direction.sign, stop = symbol.ticks(s.invalidation)
        if Double(p - stop) * d <= 0 { close(s, .cancelled, s.status == .active ? "بلغ السعر منطقة الإلغاء" : "ألغي قبل التأكيد"); return }
        if let a = s.activatedAt, let e = SessionDef.fullDay.window(containing: a)?.end, ts >= e - 60 * nsPerSec { close(s, .cancelled, "اقترب إغلاق اليوم"); return }
        if s.status == .active {
            if let t = s.targets.first, Double(p - symbol.ticks(t.price)) * d >= 0 { close(s, .completed, "بلغ الهدف الأول"); return }
            if ts - (s.activatedAt ?? ts) > Int64(cfg.maxScenarioMinutes) * 60 * nsPerSec { close(s, .cancelled, "انتهت المدة القصوى") }
        }
    }
    private func close(_ s0: Scenario, _ st: ScenarioStatus, _ note: String) {
        var s = s0
        let wasActive = s.status == .active
        s.status = st; s.statusNote = note; s.updatedAt = now
        scenario = s; scenarioClosedAt = now
        if wasActive { recentCloses[s.strategy.rawValue] = now }
        onScenario?(s)
        if wasActive { onAlert?(AlertEvent(kind: .scenarioChanged, key: "\(s.id)-\(st.rawValue)", title: "\(symbol.nameAr): \(st.nameAr)", body: note, ts: now, symbol: symbol)) }
    }

    // MARK: entry zones

    /// Zones need the contract's own complete data, no release window, and time left in the exchange day.
    private func zoneBlock(_ q: DataQuality) -> String? {
        if !q.ok { return q.reasons.first ?? "البيانات غير مكتملة" }
        if let n = newsBlock(now) { return "نافذة خبر: \(n.title)" }
        if let d = sessions.running("day", now: now), d.end - now < 15 * 60 * nsPerSec { return "اقترب إغلاق اليوم" }
        return nil
    }
    private func updateZones() {
        guard zoneBlock(quality(at: now)) == nil, let c = context() else { zones.removeAll(); return }
        for d in [Direction.long, .short] {
            if let z = zones[d] {
                // A touched zone is followed to its end. An untouched one lives while its levels do.
                if let t = z.touchedAt { if now - t <= Int64(cfg.maxScenarioMinutes) * 60 * nsPerSec { continue } }
                else if ZoneBuilder.holds(z, c) { continue }
                zones[d] = nil
            }
            if let e = zoneEnded[d], now - e < 10 * 60 * nsPerSec { continue }
            zones[d] = ZoneBuilder.build(c, d)
        }
    }
    private func trackZones(_ ts: Int64, _ p: Int) {
        for (d, z) in zones {
            if Double(p - symbol.ticks(z.invalidation)) * d.sign <= 0 { zones[d] = nil; zoneEnded[d] = ts; continue }
            if z.touchedAt == nil {
                guard p >= symbol.ticks(z.low), p <= symbol.ticks(z.high) else { continue }
                zones[d]!.touchedAt = ts
                if zoneBlock(quality(at: now)) == nil {
                    onAlert?(AlertEvent(kind: .entryZone, key: z.id, title: "\(symbol.nameAr): السعر وصل منطقة \(d == .long ? "شراء" : "بيع") محتملة", body: "\(symbol.text(z.low)) إلى \(symbol.text(z.high)). لا يوجد تأكيد بعد. الإلغاء \(symbol.text(z.invalidation)).", ts: ts, symbol: symbol))
                }
            } else if let t = z.targets.first, Double(p - symbol.ticks(t.price)) * d.sign >= 0 { zones[d] = nil; zoneEnded[d] = ts }
        }
    }
    private func zoneSnapshot(_ q: DataQuality) -> EntryZones {
        if let b = zoneBlock(q) { return EntryZones(blocked: b) }
        guard let p = lastTrade.map({ symbol.price($0.price) }) else { return EntryZones(blocked: "لا توجد بيانات") }
        func out(_ d: Direction) -> EntryZone? {
            guard var z = zones[d] else { return nil }
            z.distance = p > z.high ? z.high - p : p < z.low ? z.low - p : 0
            let pad = 0.5 * (TAcache5 ?? 0) * symbol.tickSize
            if let s = scenario, s.status == .active, s.direction == d, s.entryHigh >= z.low - pad, s.entryLow <= z.high + pad { z.state = .confirmed }
            else { z.state = z.distance == 0 ? .inside : z.touchedAt != nil ? .left : .waiting }
            return z
        }
        return EntryZones(buy: out(.long), sell: out(.short))
    }

    // MARK: alerts

    private func sessionAlert(_ e: SessionEngine.Event, _ ts: Int64) {
        guard !backfilling else { return }
        let name: (String) -> String = { $0 == "day" ? "اليوم" : $0 == "week" ? "الأسبوع" : "جلسة \(self.sessions.nameAr($0))" }
        let (id, text, price): (String, String, Int)
        switch e {
        case .newHigh(let i, let p): guard i == "day" else { return }; (id, text, price) = ("nh\(i)", "قمة جديدة لليوم", p)
        case .newLow(let i, let p): guard i == "day" else { return }; (id, text, price) = ("nl\(i)", "قاع جديد لليوم", p)
        case .brokeHigh(let i, let p): (id, text, price) = ("bh\(i)", "اختراق قمة \(name(i)) المنتهية", p)
        case .brokeLow(let i, let p): (id, text, price) = ("bl\(i)", "كسر قاع \(name(i)) المنتهية", p)
        case .rejectedHigh(let i, let p): (id, text, price) = ("rh\(i)", "رفض عند قمة \(name(i))", p)
        case .rejectedLow(let i, let p): (id, text, price) = ("rl\(i)", "رفض عند قاع \(name(i))", p)
        }
        onAlert?(AlertEvent(kind: .sessionBreak, key: "\(symbol.rawValue)-\(id)", title: "\(symbol.nameAr): \(text)", body: symbol.text(symbol.price(price)), ts: ts, symbol: symbol))
    }
    private func checkPressureShift() {
        let w = pressure.window(5, now: now)
        guard w.complete, let s = w.buyShare else { return }
        let side = s >= 0.60 ? 1 : s <= 0.40 ? -1 : 0
        if side != 0, side != pressureSide {
            if pressureSide != 0 {
                onAlert?(AlertEvent(kind: .pressureShift, key: "\(symbol.rawValue)-p", title: "\(symbol.nameAr): تحول الضغط إلى \(side > 0 ? "الشراء" : "البيع")",
                                    body: "خلال 5 دقائق: شراء \(Int((s * 100).rounded()))% وبيع \(100 - Int((s * 100).rounded()))%", ts: now, symbol: symbol))
            }
            pressureSide = side
        }
    }
    private func checkLiquidityNear() {
        guard now / nsPerSec % 5 == 0, !book.isEmpty, let p = lastTrade?.price, let a = TAcache1 else { return }
        let ref = symbol.price(p)
        for side in [Side.bid, .ask] {
            let l = liquidity.strongest(book, side: side, symbol: symbol, reference: ref, now: now, separation: separation(), count: 1)
            if let x = l.first, abs(x.distance) / symbol.tickSize <= a {
                onAlert?(AlertEvent(kind: .liquidityNear, key: "\(symbol.rawValue)-\(x.id)", title: "\(symbol.nameAr): اقتراب من سيولة \(side == .bid ? "شراء" : "بيع")",
                                    body: "\(x.size) عقد عند \(symbol.text(x.price))", ts: now, symbol: symbol))
            }
        }
        for l in watcher.levels where l.id.hasPrefix("s:") && Double(abs(l.price - p)) <= 0.5 * a {
            onAlert?(AlertEvent(kind: .sessionBreak, key: "\(symbol.rawValue)-near-\(l.id)", title: "\(symbol.nameAr): اقتراب من \(l.name)", body: symbol.text(symbol.price(l.price)), ts: now, symbol: symbol))
        }
    }

    // MARK: snapshot

    /// `wallClock` nil = replay, where the receive clock is the data itself.
    public func snapshot(wallClock: Int64? = nil) -> MarketSnapshot {
        let q = quality(at: now, wallClock: wallClock)
        let price = lastTrade.map { symbol.price($0.price) }
        var change: Double?, basis: String?
        if let p = lastTrade?.price {
            if let s = settlement, s > 0 { change = Double(p - s) / Double(s) * 100; basis = "التسوية السابقة" }
            else if let d = sessions.finished("day", now: now), let c = b60.closed.last(where: { $0.start < d.end })?.close, c > 0 { change = Double(p - c) / Double(c) * 100; basis = "آخر سعر في اليوم السابق" }
        }
        let ref = price ?? 0, sep = separation()
        let hasBook = !book.isEmpty && price != nil && bookGap == nil && !backfilling
        let sell = hasBook ? liquidity.strongest(book, side: .ask, symbol: symbol, reference: ref, now: now, separation: sep) : []
        let buy = hasBook ? liquidity.strongest(book, side: .bid, symbol: symbol, reference: ref, now: now, separation: sep) : []
        var coverage: String?
        if hasBook, let lo = book.bids.keys.min(), let hi = book.asks.keys.max() { coverage = "\(symbol.text(symbol.price(lo))) إلى \(symbol.text(symbol.price(hi)))" }
        let (main, ext) = sessions.table(symbol: symbol, now: now)
        var prof: ProfileSnapshot?
        if let a = cachedArea, let v = profile.vwap { prof = ProfileSnapshot(poc: symbol.price(a.poc), vah: symbol.price(a.vah), val: symbol.price(a.val), vwap: v * symbol.tickSize, volume: profile.total) }
        var f = marks; f.cvd = cvd
        f.topExecuted = profile.volume.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(3).map {
            FlowMark(price: symbol.price($0.key), size: $0.value, direction: .long, ts: now, estimated: false, note: "منفّذ اليوم") }
        var c = ContextSnapshot()
        c.trend5 = TA.trend(b5.closed); c.trend15 = TA.trend(b15.closed); c.trend60 = TA.trend(b60.closed)
        c.atr1 = TAcache1.map { $0 * symbol.tickSize }; c.atr5 = TAcache5.map { $0 * symbol.tickSize }; c.atr15 = TA.atr(b15.closed).map { $0 * symbol.tickSize }
        c.efficiency = TA.efficiency(b5.closed); c.intermarket = intermarket
        if let a = TAcache5, a > 0, b5.closed.count > 3, let p = lastTrade?.price { c.momentum = Double(p - b5.closed[b5.closed.count - 3].close) / a }
        c.marketState = state(c); c.riskNotes = risk()
        let windows = [1, 5, 15, 30].map { pressure.window($0, now: now) }
        var sc = scenario
        if let s = sc, s.status == .cancelled || s.status == .completed, now - (scenarioClosedAt ?? 0) > 10 * 60 * nsPerSec { sc = nil }
        if !q.ok { sc = sc?.status == .cancelled || sc?.status == .completed ? sc : nil }
        return MarketSnapshot(symbol: symbol, source: source, quality: q, price: price, bid: hasBook ? book.bestBid.map(symbol.price) : nil, ask: hasBook ? book.bestAsk.map(symbol.price) : nil,
            changePct: change, changeBasis: basis, sellLiquidity: sell, buyLiquidity: buy, bookCoverage: coverage, bookPressure: hasBook ? bookPressure() : nil, pressure: windows, sessions: main, extendedSessions: ext,
            profile: prof, flow: f, context: c, scenario: sc, zones: zoneSnapshot(q), provenance: provenance(price, change, basis, sell, buy, windows, prof, main), clockOffset: clockOffset, generatedAt: now)
    }

    private func state(_ c: ContextSnapshot) -> String {
        guard let e = c.efficiency else { return "بيانات غير كافية" }
        if let a1 = TAcache5, let long = TA.atr(b5.closed, min(60, max(14, b5.closed.count - 1))), a1 > 1.8 * long { return "تقلب مرتفع" }
        if e >= 0.35 { let up = (b5.closed.last?.close ?? 0) > (b5.closed.dropLast(20).last?.close ?? 0); return up ? "اتجاه صاعد" : "اتجاه هابط" }
        return "نطاق عرضي"
    }
    private func risk() -> [String] {
        var r: [String] = []
        if let b = book.bestBid, let a = book.bestAsk, a - b >= 4 { r.append("فارق السعر واسع: \(a - b) تكات") }
        if let n = newsBlock(now) { r.append("نافذة خبر: \(n.title)") }
        if let d = sessions.running("day", now: now), d.end - now < 30 * 60 * nsPerSec { r.append("أقل من 30 دقيقة على إغلاق اليوم") }
        if let s = scenario, s.status == .active { let w = s.direction == .long ? s.entryHigh : s.entryLow; r.append("المخاطرة لكل عقد من طرف النطاق: \(Fmt.number(abs(w - s.invalidation) * symbol.pointValue, 0)) دولار") }
        return r
    }
    private func provenance(_ price: Double?, _ ch: Double?, _ basis: String?, _ sell: [LiquidityLevel], _ buy: [LiquidityLevel], _ w: [PressureWindow], _ prof: ProfileSnapshot?, _ ses: [SessionRange]) -> [ProvenanceItem] {
        guard let s = source else { return [] }
        let src = "\(s.provider) · \(s.contract) · \(s.kind.nameAr)"
        var out: [ProvenanceItem] = []
        func a(_ id: String, _ v: String, _ m: String, _ t: Int64? = nil) { out.append(ProvenanceItem(id: id, value: v, source: src, method: m, eventTime: t ?? now)) }
        if let p = price { a("السعر الحالي", symbol.text(p), "آخر صفقة منفذة", lastTrade?.ts) }
        if let c = ch { a("نسبة التغير", Fmt.number(c, 2) + "%", "السعر مقابل \(basis ?? "")") }
        for l in sell { a("سيولة بيع \(symbol.text(l.price))", "\(l.size)", "مجموع الأوامر المعلقة المرئية عند السعر") }
        for l in buy { a("سيولة شراء \(symbol.text(l.price))", "\(l.size)", "مجموع الأوامر المعلقة المرئية عند السعر") }
        for x in w { if let b = x.buyShare { a("ضغط \(x.minutes) دقيقة", "شراء \(Fmt.number(b * 100, 0))%", "شراء عدواني \(x.buy) ÷ (شراء + بيع \(x.sell))، غير محدد \(x.unknown)\(x.complete ? "" : "، نافذة غير مكتملة")") } }
        if !book.isEmpty, !backfilling, let b = bookPressure() { a("ضغط السيولة", "شراء \(Fmt.number(b.buyShare * 100, 0))%", "الأوامر المعلقة المرئية: شراء \(b.bid) مقابل بيع \(b.ask) ضمن \(symbol.text(b.range)) من السعر في كل جانب، متوسط آخر 10 ثوانٍ. قد تُسحب قبل التنفيذ") }
        if let p = prof { a("VWAP", symbol.text(p.vwap), "Σ(سعر×حجم) ÷ Σ حجم لليوم من البيانات المستلمة"); a("POC", symbol.text(p.poc), "السعر الأعلى حجماً لليوم"); a("VAH / VAL", "\(symbol.text(p.vah)) / \(symbol.text(p.val))", "نطاق 70% من حجم اليوم") }
        let zs = zoneSnapshot(quality(at: now))
        for z in [zs.buy, zs.sell].compactMap({ $0 }) { a("منطقة \(z.direction == .long ? "شراء" : "بيع")", "\(symbol.text(z.low)) / \(symbol.text(z.high))", "\(z.reason) الإلغاء خلف المنطقة بهامش من متوسط حركة 5 دقائق", z.createdAt) }
        for r in ses { a(r.nameAr, "\(symbol.text(r.high)) / \(symbol.text(r.low))", "أعلى وأدنى صفقة في الجلسة\(r.complete ? "" : "، تغطية جزئية")") }
        return out
    }
}

extension SessionDef {
    /// Start of the exchange day for ts, reusing the cached value while it still applies.
    func fastDayStart(_ ts: Int64, cached: Int64) -> Int64? {
        if cached > 0, ts >= cached, ts < cached + 23 * 3600 * nsPerSec { return cached }
        return window(containing: ts)?.start
    }
}
