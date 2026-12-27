import Foundation
import Testing
@testable import SFCore

@Suite struct ZoneTests {
    func t(_ s: String) -> Int64 { Int64(ISO8601DateFormatter().date(from: s)!.timeIntervalSince1970) * nsPerSec }
    @Test(arguments: [SFCore.Symbol.GC, .NQ]) func zonesAreConsistent(_ sym: SFCore.Symbol) {
        let e = MarketEngine(symbol: sym); e.setSource(SourceInfo(provider: "t", contract: "SIM", kind: .simulated, hasMBO: true))
        let mk = SimMarket(sym, seed: 5), t0 = t("2026-12-14T23:30:00Z"); var seen = 0, ids: [String: EntryZone] = [:], touched = 0
        e.onAlert = { if $0.kind == .entryZone { touched += 1 } }
        e.process(mk.snapshot(ts: t0))
        for i in 1...(20 * 3600) {
            e.process(mk.step(ts: t0 + Int64(i) * nsPerSec, dt: 1))
            guard i % 60 == 30 else { continue }
            let s = e.snapshot(), z = s.zones
            if i < 3500 { #expect(z.buy == nil && z.sell == nil && z.blocked != nil) }
            for x in [z.buy, z.sell].compactMap({ $0 }) {
                seen += 1
                let d = x.direction.sign
                #expect(x.low < x.high && x.basis.count >= 2 && !x.targets.isEmpty)
                #expect((d > 0 ? x.low - x.invalidation : x.invalidation - x.high) > 0)
                for g in x.targets { #expect((d > 0 ? g.price - x.high : x.low - g.price) > 0) }
                #expect((s.price! - x.invalidation) * d > 0)
                // The numbers of an issued zone never move.
                if let o = ids[x.id] { #expect(o.low == x.low && o.high == x.high && o.invalidation == x.invalidation && o.targets == x.targets) }
                ids[x.id] = x
            }
        }
        print("ZONES \(sym.rawValue): shown \(seen) of \(2 * 1140) side-minutes, \(ids.count) zones, \(touched) touched, groups \(Dictionary(grouping: ids.values, by: { $0.basis.map { $0.hasPrefix("سيولة") ? "liq" : $0 }.sorted().joined(separator: "+") }).mapValues(\.count).sorted { $0.value > $1.value }.prefix(8))")
        #expect(seen > 50 && touched > 0)
        // A release in five minutes, then lost data: both remove every zone and say why.
        let n = e.now
        e.news = [NewsItem(id: "x", title: "CPI", country: "US", time: n + 300 * nsPerSec, impact: 1, source: "t", isCalendar: true)]
        #expect(e.snapshot().zones.buy == nil && e.snapshot().zones.blocked?.contains("CPI") == true)
        e.news = []
        let stale = e.snapshot(wallClock: n + 60 * nsPerSec).zones
        #expect(stale.buy == nil && stale.sell == nil && stale.blocked != nil)
    }
    @Test func freeDailyLevels() {
        let g = FreeQuotes.goldDay(Data(#"{"open":100,"high":110,"low":90,"close":105}"#.utf8), "d")
        #expect(g?.high == 110 && g?.low == 90 && g?.close == 105)
        #expect(FreeQuotes.goldDay(Data(#"{"error":"No x-api-key header."}"#.utf8), "d") == nil)
        let q = Data(#"{"values":[{"datetime":"2026-12-24","high":"12","low":"8","close":"10"},{"datetime":"2026-12-23","high":"22","low":"18","close":"20"}]}"#.utf8)
        #expect(FreeQuotes.qqqDay(q, t("2026-12-24T18:00:00Z"))?.high == 22)
        #expect(FreeQuotes.qqqDay(q, t("2026-12-24T22:00:00Z"))?.high == 12)
        // Sunday: the last finished gold day is Thursday, because Friday was Christmas.
        let w = FreeQuotes.finishedDay(t("2026-12-27T14:00:00Z"))
        #expect(w != nil && w!.end <= t("2026-12-24T23:00:00Z") && w!.end > t("2026-12-24T12:00:00Z"))
    }
}
