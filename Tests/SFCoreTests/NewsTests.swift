import Foundation
import Testing
@testable import SFCore

@Suite struct NewsTests {
    func t(_ s: String) -> Int64 { Int64(ISO8601DateFormatter().date(from: s)!.timeIntervalSince1970) * nsPerSec }
    @Test func builtInDatesAndDaylightSaving() {
        let m = Dictionary(grouping: OfficialNews.builtIn(), by: \.id).mapValues { $0[0].time }
        #expect(m["nfp-2027-01-08"] == t("2027-01-08T13:30:00Z"))
        #expect(m["cpi-2027-07-14"] == t("2027-07-14T12:30:00Z"))
        #expect(m["fomc-2027-01-27"] == t("2027-01-27T19:00:00Z"))
        #expect(m["fomc-2027-03-17"] == t("2027-03-17T18:00:00Z"))
        #expect(OfficialNews.releases2027.allSatisfy { $0.days.count == 12 })
        // Every built-in date is a weekday, which catches most copying mistakes.
        for x in OfficialNews.builtIn() { #expect((2...6).contains(OfficialNews.ny.component(.weekday, from: date(x.time))), "\(x.id)") }
        #expect(Fmt.shortTime(m["nfp-2027-01-08"]!) == "17:30")
    }
    @Test func fedCalendar() {
        let j = "\u{FEFF}" + #"{"events":[{"title":"FOMC Minutes","time":"2:00 p.m.","month":"2026-12","days":"30","type":"FOMC"},{"title":"FOMC Meeting","time":"2:00 p.m.","month":"2027-01","days":" 27","type":"FOMC"},{"title":"Speech - Vice Chair for Supervision A B","time":"12:15 p.m.","month":"2027-01","days":"5","type":"Speeches"},{"title":"Speech - Chair C D","time":"9:00 a.m.","month":"2027-01","days":"6","type":"Speeches"},{"title":"H.15","time":"4:15 p.m.","month":"2027-01","days":"5","type":"Stat"},{"type":"FOMC","title":"broken"},{"title":"FOMC Meeting","time":"","month":"2027-01","days":"26-27","type":"FOMC"}]}"#
        let x = OfficialNews.fed(Data(j.utf8))
        #expect(x.count == 4)
        #expect(x[0].time == t("2026-12-30T19:00:00Z") && x[0].impact == 1)
        #expect(x[1].id == "fomc-2027-01-27")
        #expect(x[2].time == t("2027-01-05T17:15:00Z") && x[2].impact == 2)
        #expect(x[3].impact == 1)
        #expect(OfficialNews.fed(Data("<html>".utf8)).isEmpty)
        // The live calendar and the built-in one describe the same meeting once.
        #expect(OfficialNews.merge(fed: x, bea: []).filter { $0.id == "fomc-2027-01-27" }.count == 1)
    }
    @Test func beaReplacesBuiltInDays() {
        let x = OfficialNews.bea(Data(#"{"file":"x","Gross Domestic Product":{"release_dates":["2027-01-29T13:30:00+00:00"]}}"#.utf8))
        #expect(x.map(\.id) == ["gdp-2027-01-29"])
        let m = OfficialNews.merge(fed: [], bea: x)
        #expect(m.filter { $0.source == "BEA" }.count == 1 && m.contains { $0.id == "cpi-2027-01-13" })
    }
    @Test func rssHeadlines() {
        let r = #"<?xml version="1.0"?><rss><channel><title>Feed</title><item><title>Rates &amp; policy</title><link><![CDATA[https://www.federalreserve.gov/a.htm]]></link><pubDate><![CDATA[Wed, 9 Dec 2026 19:00:00 GMT]]></pubDate></item><item><title>Other</title><link>https://evil.example/x</link><pubDate>Wed, 23 Dec 2026 08:30:00 EST</pubDate></item><item><title>No date</title></item></channel></rss>"#
        let x = OfficialNews.headlines(Data(r.utf8), source: "Federal Reserve", host: "www.federalreserve.gov", monetary: true)
        #expect(x.count == 2)
        #expect(x[0].title == "Rates & policy" && x[0].time == t("2026-12-09T19:00:00Z") && x[0].url != nil && !x[0].isCalendar)
        #expect(x[1].time == t("2026-12-23T13:30:00Z") && x[1].url == nil)
    }
    @Test func freeQuotes() {
        let g = FreeQuotes.gold(Data(#"{"currency":"USD","price":100.5,"symbol":"XAU","updatedAt":"2026-12-27T14:33:46Z"}"#.utf8), 1)
        #expect(g?.price == 100.5 && g?.sourceTime == t("2026-12-27T14:33:46Z"))
        #expect(FreeQuotes.gold(Data(#"{"currency":"EUR","price":100.5,"symbol":"XAU","updatedAt":"2026-12-27T14:33:46Z"}"#.utf8), 1) == nil)
        let q = FreeQuotes.qqq(Data(#"{"symbol":"QQQ","close":"110","previous_close":"100","timestamp":5,"last_quote_at":9}"#.utf8), 1)
        #expect(q?.price == 110 && abs((q?.changePct ?? 0) - 10) < 1e-9 && q?.sourceTime == 9 * nsPerSec)
        let bad = Data(#"{"code":401,"status":"error"}"#.utf8)
        #expect(FreeQuotes.qqq(bad, 1) == nil && FreeQuotes.badKey(bad))
        // 800 a day is the free limit for Nasdaq.
        var n = 0, at = t("2026-12-28T05:00:00Z"); let end = at + 86400 * nsPerSec
        while at < end { n += 1; at += FreeQuotes.interval(.NQ, at) * nsPerSec }
        #expect(n < 500)
    }
    @Test func oldSettingsStillLoad() throws {
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"source":"bridge","newsEnabled":true,"bridgePort":5000}"#.utf8))
        #expect(s.source == .bridge && s.bridgePort == 5000 && s.newsSource == .official && !s.alerts.isEmpty)
    }
    @Test func bookPressureCountsEqualDistance() {
        let e = MarketEngine(symbol: .GC); e.setSource(SourceInfo(provider: "t", contract: "GC-SIM", kind: .simulated, hasMBO: true))
        let mk = SimMarket(.GC, seed: 3), t0 = t("2026-12-15T10:00:00Z")
        e.process(mk.snapshot(ts: t0))
        #expect(e.snapshot().bookPressure == nil)
        for i in 1...7200 { e.process(mk.step(ts: t0 + Int64(i) * nsPerSec, dt: 1)) }
        let s = e.snapshot(); let b = s.bookPressure
        #expect(b != nil)
        if let b {
            #expect(b.bid > 0 && b.ask > 0 && b.range > 0 && b.buyShare > 0 && b.buyShare < 1 && b.before != nil)
            let n = Int((b.range * 10).rounded())
            let bid = (0..<n).reduce(0) { $0 + (e.book.bids[e.book.bestBid! - $1]?.size ?? 0) }, ask = (0..<n).reduce(0) { $0 + (e.book.asks[e.book.bestAsk! + $1]?.size ?? 0) }
            #expect(abs(bid - b.bid) <= bid / 5 && abs(ask - b.ask) <= ask / 5)
            #expect(s.provenance.contains { $0.id == "ضغط السيولة" })
        }
        #expect(MarketEngine(symbol: .NQ).snapshot().bookPressure == nil)
    }
}
