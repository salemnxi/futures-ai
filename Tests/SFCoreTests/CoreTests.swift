import XCTest
@testable import SFCore

func ns(_ iso: String) -> Int64 { Int64(ISO8601DateFormatter().date(from: iso)!.timeIntervalSince1970) * nsPerSec }
let T0 = ns("2026-12-16T15:00:00Z")
func tr(_ ts: Int64, _ p: Int, _ z: Int, _ a: Aggressor) -> MarketEvent { MarketEvent(ts: ts, recv: ts, kind: .trade(price: p, size: z, aggressor: a)) }

final class PriceTests: XCTestCase {
    func testTickSizesDiffer() {
        XCTAssertEqual(Symbol.GC.tickSize, 0.10); XCTAssertEqual(Symbol.NQ.tickSize, 0.25)
        XCTAssertEqual(Symbol.GC.tickValue, 10, accuracy: 1e-9); XCTAssertEqual(Symbol.NQ.tickValue, 5, accuracy: 1e-9)
        XCTAssertEqual(Symbol.GC.exactTicks(1234.5), 12345)
        XCTAssertNil(Symbol.GC.exactTicks(1234.55)); XCTAssertNil(Symbol.NQ.exactTicks(100.10)); XCTAssertNil(Symbol.NQ.exactTicks(.nan))
        XCTAssertEqual(Symbol.NQ.text(12345.25), "12,345.25")
    }
}

final class BookTests: XCTestCase {
    func testAgainstBruteForce() {
        var g = SplitMix(5); let b = OrderBook(); var ref: [UInt64: (Side, Int, Int)] = [:]
        for i in 0..<20000 {
            let act = g.int(0...3)
            if act <= 1 || ref.isEmpty { let s: Side = g.int(0...1) == 0 ? .bid : .ask, p = s == .bid ? 1000 - g.int(1...80) : 1000 + g.int(1...80), z = g.int(1...20); b.apply(.add, id: UInt64(i + 1), side: s, price: p, size: z); ref[UInt64(i + 1)] = (s, p, z) }
            else {
                let k = ref.keys.sorted()[g.int(0...(ref.count - 1))], o = ref[k]!
                if act == 2 { let p = o.0 == .bid ? 1000 - g.int(1...80) : 1000 + g.int(1...80), z = g.int(1...20); b.apply(.modify, id: k, side: o.0, price: p, size: z); ref[k] = (o.0, p, z) }
                else { let c = g.int(1...o.2); b.apply(.cancel, id: k, side: o.0, price: o.1, size: c); ref[k] = c == o.2 ? nil : (o.0, o.1, o.2 - c) }
            }
            if i % 500 == 0 {
                for s in [Side.bid, .ask] {
                    var lv: [Int: OrderBook.Level] = [:]
                    for o in ref.values where o.0 == s { lv[o.1, default: .init(size: 0, orders: 0)].size += o.2; lv[o.1]!.orders += 1 }
                    XCTAssertEqual(lv, s == .bid ? b.bids : b.asks)
                    XCTAssertEqual(s == .bid ? lv.keys.max() : lv.keys.min(), s == .bid ? b.bestBid : b.bestAsk)
                }
            }
        }
        XCTAssertEqual(b.orphanCount, 0)
        b.apply(.cancel, id: 999_999, side: .bid, price: 1, size: 1); XCTAssertEqual(b.orphanCount, 1)
    }
    func testLevelsAndCross() {
        let b = OrderBook(); b.set(.bid, price: 10, size: 5); b.set(.ask, price: 11, size: 5); XCTAssertFalse(b.isCrossed)
        b.set(.bid, price: 11, size: 1); XCTAssertTrue(b.isCrossed); b.set(.bid, price: 11, size: 0); XCTAssertEqual(b.bestBid, 10)
    }
}

final class FlowTests: XCTestCase {
    func testPressureCountsOnlyReportedAggressor() {
        let p = PressureEngine()
        p.add(ts: T0, size: 30, aggressor: .buy); p.add(ts: T0 + 10 * nsPerSec, size: 10, aggressor: .sell); p.add(ts: T0 + 20 * nsPerSec, size: 7, aggressor: .unknown)
        let w = p.window(1, now: T0 + 30 * nsPerSec)
        XCTAssertEqual([w.buy, w.sell, w.unknown], [30, 10, 7]); XCTAssertEqual(w.buyShare!, 0.75, accuracy: 1e-12); XCTAssertFalse(w.complete)
        let later = p.window(1, now: T0 + 65 * nsPerSec); XCTAssertEqual([later.buy, later.sell], [0, 10]); XCTAssertTrue(later.complete)
        XCTAssertNil(p.window(1, now: T0 + 7200 * nsPerSec).buyShare, "no trades means no percentage")
    }
    func testPressurePrevious() {
        let p = PressureEngine()
        for i in 0..<120 { p.add(ts: T0 + Int64(i) * nsPerSec, size: 1, aggressor: i < 60 ? .sell : .buy) }
        let w = p.window(1, now: T0 + 119 * nsPerSec); XCTAssertEqual(w.buyShare, 1); XCTAssertEqual(w.prevBuyShare, 0)
    }
    func testProfile() {
        let v = VolumeProfileEngine(); for (p, z) in [(100, 10), (101, 20), (102, 50), (103, 15), (104, 5)] { v.add(price: p, size: z) }
        XCTAssertEqual(v.vwap!, (1000 + 2020 + 5100 + 1545 + 520) / 100, accuracy: 1e-9)
        let a = v.valueArea()!; XCTAssertEqual(a.poc, 102); XCTAssertTrue(a.val <= 101 && a.vah >= 102)
        XCTAssertGreaterThanOrEqual((a.val...a.vah).reduce(0) { $0 + (v.volume[$1] ?? 0) }, 70)
    }
    func testStackedImbalance() {
        var b = Bar(start: 0, open: 10, high: 15, low: 10, close: 15)
        for p in 11...14 { b.footprint[p] = (0, 30) }; for p in 10...13 { b.footprint[p, default: (0, 0)].bid = 5 }
        XCTAssertEqual(FootprintEngine.stacked(b, ratio: 3, count: 3, minVolume: 10).buy, [11, 12, 13, 14])
        XCTAssertEqual(FootprintEngine.stacked(b, ratio: 3, count: 3, minVolume: 10).sell, [])
    }
    func testAbsorption() {
        let a = AbsorptionEngine()
        for i in 0..<20 { a.add(ts: T0 + Int64(i) * nsPerSec, price: 100, size: 10, aggressor: .sell) }
        XCTAssertTrue(a.detect(now: T0 + 20 * nsPerSec, windowSec: 60, multiple: 4, baseline: 10).isEmpty, "price has not left the level")
        a.add(ts: T0 + 21 * nsPerSec, price: 103, size: 1, aggressor: .buy)
        let d = a.detect(now: T0 + 22 * nsPerSec, windowSec: 60, multiple: 4, baseline: 10)
        XCTAssertEqual(d.count, 1); XCTAssertEqual(d[0].price, 100); XCTAssertEqual(d[0].size, 200); XCTAssertEqual(d[0].dir, .long)
        XCTAssertTrue(a.detect(now: T0 + 23 * nsPerSec, windowSec: 60, multiple: 4, baseline: 10).isEmpty, "reported once")
        XCTAssertTrue(a.detect(now: T0 + 23 * nsPerSec, windowSec: 60, multiple: 4, baseline: nil).isEmpty)
    }
    func testIcebergNeedsMoreThanDisplayed() {
        let e = IcebergEngine(), o = OrderBook.Order(side: .bid, price: 100, size: 10)
        XCTAssertNil(e.fill(id: 1, size: 10, order: o)); let h = e.fill(id: 1, size: 5, order: o)
        XCTAssertEqual(h?.executed, 15); XCTAssertEqual(h?.shown, 10); XCTAssertNil(e.fill(id: 1, size: 5, order: o)); XCTAssertNil(e.fill(id: 2, size: 5, order: nil))
    }
}

final class LiquidityTests: XCTestCase {
    func testTopThreeAndStates() {
        let b = OrderBook(), l = LiquidityEngine()
        for i in 1...50 { b.set(.ask, price: 1000 + i, size: 5); b.set(.bid, price: 1000 - i, size: 5) }
        for (p, z) in [(1005, 100), (1006, 90), (1030, 80), (1049, 70)] { b.set(.ask, price: p, size: z) }
        for (p, z) in [(990, 60), (980, 60), (970, 60)] { b.set(.bid, price: p, size: z) }
        l.sample(b, now: T0)
        XCTAssertEqual(l.strongest(b, side: .ask, symbol: .GC, reference: 100, now: T0, separation: 3).map(\.size), [70, 80, 100], "1006 is part of the 1005 zone; no range limit")
        XCTAssertEqual(l.strongest(b, side: .ask, symbol: .GC, reference: 100, now: T0, separation: 3).first!.distance, 4.9, accuracy: 1e-9)
        b.set(.bid, price: 990, size: 90); b.set(.bid, price: 980, size: 30); b.set(.bid, price: 970, size: 30)
        l.trade(ts: T0 + 20 * nsPerSec, price: 970, size: 30)
        l.sample(b, now: T0 + 30 * nsPerSec)
        XCTAssertEqual(l.strongest(b, side: .bid, symbol: .GC, reference: 100, now: T0 + 30 * nsPerSec, separation: 3).map(\.state), [.growing, .pulling, .filling])
    }
    func testLargestMatchesSort() {
        var g = SplitMix(9); var lv: [Int: OrderBook.Level] = [:]; for p in 0..<3000 { lv[p] = .init(size: g.int(1...200), orders: 1) }
        let s = lv.sorted { $0.value.size != $1.value.size ? $0.value.size > $1.value.size : abs($0.key - 1500) != abs($1.key - 1500) ? abs($0.key - 1500) < abs($1.key - 1500) : $0.key < $1.key }.prefix(25).map(\.key)
        XCTAssertEqual(LiquidityEngine.largest(lv, 25, near: 1500).map(\.0), Array(s))
    }
}

final class SessionTests: XCTestCase {
    let lon = SessionDef.defaults[1], ny = SessionDef.defaults[2], asia = SessionDef.defaults[0]
    func testDaylightSaving() {
        XCTAssertEqual(lon.window(containing: ns("2026-01-14T12:00:00Z"))!.start, ns("2026-01-14T08:00:00Z"))
        XCTAssertEqual(lon.window(containing: ns("2026-07-15T12:00:00Z"))!.start, ns("2026-07-15T07:00:00Z"))
        XCTAssertEqual(ny.window(containing: ns("2026-01-14T15:00:00Z"))!.start, ns("2026-01-14T13:00:00Z"))
        // US clocks change on 8 March 2026, UK clocks on 29 March: three weeks with a different gap.
        XCTAssertEqual(ny.window(containing: ns("2026-03-18T15:00:00Z"))!.start, ns("2026-03-18T12:00:00Z"))
        XCTAssertEqual(lon.window(containing: ns("2026-03-18T12:00:00Z"))!.start, ns("2026-03-18T08:00:00Z"))
        XCTAssertEqual(asia.window(containing: ns("2026-07-15T01:00:00Z"))!.start, ns("2026-07-15T00:00:00Z"))
        XCTAssertNil(lon.window(containing: ns("2026-01-14T20:00:00Z")))
    }
    func testExchangeDayAndWeek() {
        let w = SessionDef.fullDay.window(containing: ns("2026-12-16T02:00:00Z"))!
        XCTAssertEqual(w.start, ns("2026-12-15T23:00:00Z")); XCTAssertEqual(w.end, ns("2026-12-16T22:00:00Z"))
        XCTAssertEqual(CMECalendar.weekStart(ns("2026-12-16T12:00:00Z")), ns("2026-12-13T23:00:00Z"))
        XCTAssertEqual(CMECalendar.weekStart(ns("2026-12-13T23:30:00Z")), ns("2026-12-13T23:00:00Z"))
        XCTAssertEqual(CMECalendar.weekStart(ns("2026-12-13T22:30:00Z")), ns("2026-12-06T23:00:00Z"))
        XCTAssertEqual(CMECalendar.tradeDate(ns("2026-12-15T23:30:00Z")), "2026-12-16")
    }
    func testCalendar() {
        XCTAssertEqual(CMECalendar.state(ns("2026-12-19T12:00:00Z")), .weekend); XCTAssertEqual(CMECalendar.state(ns("2026-12-16T22:30:00Z")), .dailyBreak)
        XCTAssertEqual(CMECalendar.state(ns("2027-01-01T15:00:00Z")), .holiday("رأس السنة")); XCTAssertTrue(CMECalendar.state(ns("2027-01-18T15:00:00Z")).isTrading)
        XCTAssertEqual(CMECalendar.state(ns("2026-12-16T15:00:00Z")), .open)
        XCTAssertEqual(CMECalendar.tradingHours(from: ns("2026-12-18T22:00:00Z"), to: ns("2026-12-20T23:00:00Z")), 0)
    }
    func testNextOpenAndNoDefaultSource() {
        XCTAssertEqual(CMECalendar.nextOpen(ns("2026-12-27T14:23:00Z")), ns("2026-12-27T23:00:00Z"), "Monday 03:00 in Dubai")
        XCTAssertEqual(CMECalendar.nextOpen(ns("2026-12-16T22:30:00Z")), ns("2026-12-16T23:00:00Z"))
        XCTAssertEqual(CMECalendar.nextOpen(ns("2026-12-31T22:30:00Z")), ns("2027-01-03T23:00:00Z"), "New Year then weekend")
        XCTAssertEqual(AppSettings().source, .free, "the default is a labelled reference price, never simulation")
    }
    func testHighLowBreakReject() {
        let s = SessionEngine(); let o = ns("2026-12-16T08:00:00Z")
        _ = s.trade(ts: o - 3600 * nsPerSec, price: 100, tolerance: 3)
        _ = s.trade(ts: o, price: 100, tolerance: 3)
        XCTAssertTrue(s.trade(ts: o + nsPerSec, price: 110, tolerance: 3).contains(.newHigh("london", 110)))
        _ = s.trade(ts: o + 2 * nsPerSec, price: 95, tolerance: 3)
        let after = ns("2026-12-16T17:00:00Z")
        XCTAssertTrue(s.trade(ts: after, price: 111, tolerance: 3).contains(.brokeHigh("london", 110)))
        XCTAssertFalse(s.trade(ts: after + 1, price: 112, tolerance: 3).contains(.brokeHigh("london", 110)))
        XCTAssertFalse(s.trade(ts: after + 2, price: 108, tolerance: 3).contains(.rejectedHigh("london", 110)))
        XCTAssertTrue(s.trade(ts: after + 3, price: 107, tolerance: 3).contains(.rejectedHigh("london", 110)))
        let row = s.table(symbol: .GC, now: after + 4).main.first { $0.id == "london" }!
        XCTAssertEqual(row.high, 11.0, accuracy: 1e-9); XCTAssertEqual(row.low, 9.5, accuracy: 1e-9); XCTAssertEqual(row.highState, .rejected); XCTAssertEqual(row.lowState, .none)
        XCTAssertTrue(row.complete, "data began before London opened"); XCTAssertFalse(s.ranges["day"]!.last!.complete, "data began after the exchange day opened")
    }
    func testPreviousDayAcrossWeekendButNotAcrossMissingDay() {
        func table(_ a: String, _ b: String) -> [SessionRange] { let s = SessionEngine(); _ = s.trade(ts: ns(a), price: 100, tolerance: 3); _ = s.trade(ts: ns(b), price: 101, tolerance: 3); return s.table(symbol: .GC, now: ns(b)).main }
        XCTAssertNotNil(table("2026-12-18T15:00:00Z", "2026-12-21T15:00:00Z").first { $0.id == "prevday" }, "Friday precedes Monday")
        XCTAssertNil(table("2026-12-15T15:00:00Z", "2026-12-17T15:00:00Z").first { $0.id == "prevday" }, "Wednesday is missing")
    }
    func testTimers() {
        let t = ns("2026-12-16T15:03:20Z")
        XCTAssertEqual(CandleTimer.frames.map { CandleTimer.remaining($0.seconds, exchangeNow: t) }, [40, 40, 100, 700, 1600, 3400])
        XCTAssertEqual(CandleTimer.remaining(60, exchangeNow: ns("2026-12-16T15:03:00Z")), 60); XCTAssertEqual(CandleTimer.remaining(60, exchangeNow: t + 1), 40); XCTAssertEqual(CandleTimer.text(3400), "56:40")
    }
}

final class EngineTests: XCTestCase {
    func engine(_ kind: DataKind = .live) -> MarketEngine { let e = MarketEngine(symbol: .GC); e.setSource(.init(provider: "test", contract: "GCG7", kind: kind, hasMBO: true)); return e }
    func warm(_ e: MarketEngine, seed: UInt64 = 3, minutes: Int = 90) -> SimMarket {
        let m = SimMarket(.GC, seed: seed); e.process(m.snapshot(ts: T0)); for i in 1...(minutes * 60) { e.process(m.step(ts: T0 + Int64(i) * nsPerSec, dt: 1)) }; return m
    }
    func testQualityGate() {
        let e = engine(); XCTAssertFalse(e.quality(at: 0).ok); _ = warm(e)
        XCTAssertTrue(e.quality(at: e.now).ok, "\(e.quality(at: e.now).reasons)")
        XCTAssertFalse(e.quality(at: e.now, wallClock: e.lastRecv + 16 * nsPerSec).ok, "stale")
        e.process(MarketEvent(ts: e.now, recv: e.now, kind: .gap("x"))); XCTAssertFalse(e.quality(at: e.now).ok)
        XCTAssertTrue(e.snapshot().sellLiquidity.isEmpty, "an incomplete book is not shown")
        let d = engine(.delayed); _ = warm(d); XCTAssertFalse(d.quality(at: d.now).ok, "delayed data gives no signals")
    }
    func testEmptyEngineSnapshot() { let s = engine().snapshot(wallClock: nowNs()); XCTAssertFalse(s.quality.ok); XCTAssertNil(s.price); XCTAssertNil(s.pressure[0].buyShare); XCTAssertTrue(s.provenance.allSatisfy { !$0.value.isEmpty }) }
    func testLatencyGate() {
        let e = engine(); let m = warm(e)
        for var x in m.step(ts: e.now + nsPerSec, dt: 1) { x.recv += 5 * nsPerSec; e.process(x) }
        XCTAssertTrue(e.quality(at: e.now).reasons.contains { $0.contains("تأخر") })
    }
    func testGapCancelsScenarioAndStopsNewOnes() {
        let e = engine(.simulated); var last: [Scenario] = []; e.onScenario = { last.append($0) }
        let m = SimMarket(.GC, seed: 11); e.process(m.snapshot(ts: T0)); var i = 0
        while e.scenario?.status != .active, i < 6 * 3600 { i += 1; e.process(m.step(ts: T0 + Int64(i) * nsPerSec, dt: 1)) }
        XCTAssertEqual(e.scenario?.status, .active)
        e.process(MarketEvent(ts: e.now, recv: e.now, kind: .gap("انقطاع"))); let n = last.count
        for _ in 0..<1800 { i += 1; e.process(m.step(ts: T0 + Int64(i) * nsPerSec, dt: 1)) }
        XCTAssertEqual(last[n].status, .cancelled); XCTAssertEqual(last.count, n + 1, "nothing is issued while the book is incomplete")
    }
    func testScenarioInvariants() {
        var seen = 0
        for seed in 20..<24 {
            let e = engine(.simulated)
            e.onScenario = { s in
                guard s.status == .active else { return }
                seen += 1; let d = s.direction.sign
                XCTAssertTrue(s.evidence.filter(\.required).allSatisfy(\.met)); XCTAssertGreaterThanOrEqual(Set(s.evidence.filter(\.met).map(\.group)).count, 3)
                XCTAssertGreaterThan((s.entryLow - s.invalidation) * d, 0); XCTAssertGreaterThan((s.entryHigh - s.invalidation) * d, 0)
                let worst = d > 0 ? s.entryHigh : s.entryLow
                XCTAssertGreaterThanOrEqual((s.targets[0].price - worst) * d + 1e-9, abs(worst - s.invalidation)); XCTAssertFalse(s.targets[0].basis.isEmpty)
            }
            _ = warm(e, seed: UInt64(seed), minutes: 360)
        }
        XCTAssertGreaterThan(seen, 5)
    }
    func testNewsBlocksScenarios() {
        let e = engine(.simulated); var n = 0; e.onScenario = { _ in n += 1 }; e.newsConnected = true
        e.news = (0..<40).map { NewsItem(id: "\($0)", title: "CPI", country: "US", time: T0 + Int64($0) * 600 * nsPerSec, impact: 1, source: "t", isCalendar: true) }
        _ = warm(e, seed: 20, minutes: 360); XCTAssertEqual(n, 0)
    }
    func testDeterministic() {
        func run() -> [String] { let e = engine(.simulated); var o: [String] = []; e.onScenario = { o.append("\($0.id)\($0.status)\($0.entryLow)\($0.invalidation)") }; _ = warm(e, seed: 20, minutes: 300); return o }
        XCTAssertEqual(run(), run())
    }
    func testEveryShownValueHasProvenance() {
        let e = engine(.simulated); _ = warm(e); let s = e.snapshot(), ids = Set(s.provenance.map(\.id))
        XCTAssertTrue(ids.contains("السعر الحالي")); XCTAssertEqual(s.sellLiquidity.count, 3); XCTAssertEqual(s.buyLiquidity.count, 3)
        for l in s.sellLiquidity { XCTAssertTrue(ids.contains("سيولة بيع \(Symbol.GC.text(l.price))")); XCTAssertGreaterThan(l.distance, 0) }
        XCTAssertTrue(s.provenance.allSatisfy { !$0.source.isEmpty && !$0.method.isEmpty && $0.eventTime > 0 })
    }
}

final class BacktestTests: XCTestCase {
    /// No strategy can win on a random walk unless it sees the future. After costs the mean must be negative.
    func testNoLookAheadOnRandomWalk() throws {
        var all: [SimTrade] = []; let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 6) { i in
            let s: Symbol = i % 2 == 0 ? .GC : .NQ
            let r = try! Backtester(symbol: s, data: .simulated(days: 1, seed: UInt64(100 + i), start: ns("2026-09-13T22:00:00Z"), trends: false)).run(.defaults(s))
            lock.lock(); all += r.trades; lock.unlock()
        }
        XCTAssertGreaterThan(all.count, 80); let m = all.reduce(0) { $0 + $1.r } / Double(all.count)
        XCTAssertLessThan(m, 0.1, "mean \(m) over \(all.count)")
        let odd = all.filter { !($0.exitTs >= $0.entryTs && $0.minutes <= 61 && $0.date == CMECalendar.tradeDate($0.exitTs)) }
        XCTAssertTrue(odd.isEmpty, "\(odd.prefix(2))")
    }
    func testDisplayGate() {
        XCTAssertEqual(StatisticalValidation.wilson(50, 100)!.0, 0.4038, accuracy: 1e-3)
        func t(_ n: Int) -> [SimTrade] { (0..<n).map { SimTrade(strategy: .vwapReclaim, direction: .long, date: "", session: "", trending: true, nearNews: false, entryTs: 0, exitTs: Int64($0), entry: 1, exit: 1, outcome: "target", r: 1, netUSD: 1) } }
        XCTAssertFalse(StatisticalValidation.stats("a", t(99)).sufficient); XCTAssertTrue(StatisticalValidation.stats("a", t(100)).sufficient)
    }
}
