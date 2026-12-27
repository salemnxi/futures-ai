import Foundation

/// Free news and calendar from US government publishers. No key, no forecasts and no actual figures.
///   Calendar: OMB "Schedule of Release Dates for Principal Federal Economic Indicators for 2027" and the Fed's 2027 FOMC dates (built in, read 2026-12-27),
///             refreshed from the Federal Reserve calendar and BEA release dates.
///   Headlines: Federal Reserve and BEA RSS feeds. BLS refuses automated requests, so its dates come only from the OMB schedule.
public final class OfficialNews {
    static let ny: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c }()
    static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Int64 {
        Int64(ny.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!.timeIntervalSince1970) * nsPerSec
    }
    struct Release { var id: String, title: String, impact: Int, hour: Int, minute: Int, days: [Int], source: String }
    /// Day of the month for January to December 2027. 0 = none.
    static let releases2027: [Release] = [
        .init(id: "nfp", title: "الوظائف الأمريكية NFP والبطالة", impact: 1, hour: 8, minute: 30, days: [8, 5, 5, 2, 7, 4, 2, 6, 3, 8, 5, 3], source: "BLS"),
        .init(id: "cpi", title: "التضخم الأمريكي CPI", impact: 1, hour: 8, minute: 30, days: [13, 11, 10, 13, 12, 10, 14, 11, 14, 14, 10, 10], source: "BLS"),
        .init(id: "ppi", title: "أسعار المنتجين PPI", impact: 1, hour: 8, minute: 30, days: [14, 12, 12, 14, 13, 11, 15, 10, 10, 15, 12, 15], source: "BLS"),
        .init(id: "retail", title: "مبيعات التجزئة", impact: 1, hour: 8, minute: 30, days: [15, 17, 16, 16, 14, 16, 16, 16, 16, 15, 16, 15], source: "Census"),
        .init(id: "pce", title: "الدخل والإنفاق وتضخم PCE", impact: 1, hour: 8, minute: 30, days: [28, 25, 31, 29, 27, 25, 29, 25, 30, 28, 24, 22], source: "BEA"),
        .init(id: "gdp", title: "الناتج المحلي الإجمالي GDP", impact: 1, hour: 8, minute: 30, days: [28, 25, 31, 29, 27, 25, 29, 25, 30, 28, 24, 22], source: "BEA"),
        .init(id: "durable", title: "طلبيات السلع المعمرة", impact: 2, hour: 8, minute: 30, days: [27, 25, 25, 27, 27, 25, 28, 25, 27, 27, 24, 22], source: "Census"),
        .init(id: "eci", title: "تكلفة التوظيف ECI", impact: 2, hour: 8, minute: 30, days: [29, 0, 0, 30, 0, 0, 30, 0, 0, 29, 0, 0], source: "BLS"),
        .init(id: "indpro", title: "الإنتاج الصناعي", impact: 2, hour: 9, minute: 15, days: [15, 17, 15, 15, 17, 16, 16, 17, 16, 18, 17, 16], source: "Federal Reserve"),
    ]
    /// Second day of each 2027 meeting. The Fed calls each date tentative until the meeting before it.
    static let fomc2027 = [(1, 27), (3, 17), (4, 28), (6, 9), (7, 28), (9, 15), (10, 27), (11, 17)]

    static func item(_ id: String, _ title: String, _ t: Int64, _ impact: Int, _ src: String) -> NewsItem { NewsItem(id: "\(id)-\(tradeDay(t))", title: title, country: "US", time: t, impact: impact, source: src, isCalendar: true) }
    static func tradeDay(_ t: Int64) -> String { let c = ny.dateComponents([.year, .month, .day], from: date(t)); return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!) }
    public static func builtIn() -> [NewsItem] {
        releases2027.flatMap { r in r.days.enumerated().compactMap { i, d in d == 0 ? nil : item(r.id, r.title, at(2027, i + 1, d, r.hour, r.minute), r.impact, r.source) } }
            + fomc2027.flatMap { m, d in [item("fomc", "قرار الفائدة من الفيدرالي", at(2027, m, d, 14, 0), 1, "Federal Reserve"), item("presser", "المؤتمر الصحفي للفيدرالي", at(2027, m, d, 14, 30), 1, "Federal Reserve")] }
    }
    /// federalreserve.gov/json/calendar.json: rate decisions, minutes, Beige Book, speeches and testimony.
    static func fed(_ d: Data) -> [NewsItem] {
        var s = d; if s.starts(with: [0xEF, 0xBB, 0xBF]) { s = Data(s.dropFirst(3)) }
        guard let o = try? JSONSerialization.jsonObject(with: s) as? [String: Any], let ev = o["events"] as? [[String: Any]] else { return [] }
        return ev.compactMap { e in
            guard let type = e["type"] as? String, let title = e["title"] as? String, let ym = (e["month"] as? String)?.split(separator: "-").compactMap({ Int($0) }), ym.count == 2, ym[0] >= 2026,
                  let day = (e["days"] as? String).flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), (1...31).contains(day), let (h, m) = clock(e["time"] as? String ?? "") else { return nil }
            let t = at(ym[0], ym[1], day, h, m), low = title.lowercased(), src = "Federal Reserve"
            switch type {
            case "FOMC":
                if low.contains("minutes") { return item("minutes", "محضر اجتماع الفيدرالي", t, 1, src) }
                if low.contains("press") { return item("presser", "المؤتمر الصحفي للفيدرالي", t, 1, src) }
                return low.contains("meeting") ? item("fomc", "قرار الفائدة من الفيدرالي", t, 1, src) : nil
            case "Beige": return item("beige", "تقرير Beige Book", t, 2, src)
            case "Speeches", "Testimony":
                let who = title.components(separatedBy: " - ").last ?? title
                let chair = who.contains("Chair") && !who.contains("Vice Chair")
                var x = item("talk", "\(type == "Testimony" ? "شهادة" : "كلمة"): \(who)", t, chair ? 1 : 2, src); x.id += "-\(h)\(m)-\(who)"; return x
            default: return nil
            }
        }
    }
    /// "2:00 p.m." in New York time.
    static func clock(_ s: String) -> (Int, Int)? {
        let l = s.lowercased(), p = l.prefix { $0.isNumber || $0 == ":" }.split(separator: ":").compactMap { Int($0) }
        guard let h = p.first, (1...12).contains(h), l.contains("p.m") || l.contains("a.m") else { return nil }
        return (h % 12 + (l.contains("p.m") ? 12 : 0), p.count > 1 ? p[1] : 0)
    }
    /// BEA release dates replace the built-in GDP and PCE days when they can be read.
    static func bea(_ d: Data) -> [NewsItem] {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        let f = ISO8601DateFormatter()
        return [("Gross Domestic Product", "gdp", "الناتج المحلي الإجمالي GDP"), ("Personal Income and Outlays", "pce", "الدخل والإنفاق وتضخم PCE")].flatMap { k, id, t -> [NewsItem] in
            (((o[k] as? [String: Any])?["release_dates"] as? [String]) ?? []).compactMap { f.date(from: $0) }.map { item(id, t, Int64($0.timeIntervalSince1970) * nsPerSec, 1, "BEA") }
        }
    }
    static func merge(fed: [NewsItem], bea: [NewsItem]) -> [NewsItem] {
        var m: [String: NewsItem] = [:]
        for x in builtIn() where bea.isEmpty || x.source != "BEA" { m[x.id] = x }
        for x in bea + fed { m[x.id] = x }
        return m.values.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
    }

    /// Minimal RSS reader: title, link, date.
    final class RSS: NSObject, XMLParserDelegate {
        var out: [(title: String, link: String, time: Int64)] = []
        private var inItem = false, text = "", cur: [String: String] = [:]
        static let df: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, d MMM yyyy HH:mm:ss zzz"; return f }()
        static func parse(_ d: Data) -> [(title: String, link: String, time: Int64)] { let r = RSS(), p = XMLParser(data: d); p.shouldResolveExternalEntities = false; p.delegate = r; p.parse(); return r.out }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) { if e == "item" { inItem = true; cur = [:] }; text = "" }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            guard inItem else { return }
            cur[e] = text.trimmingCharacters(in: .whitespacesAndNewlines); text = ""
            if e == "item" { inItem = false; if let t = cur["title"], !t.isEmpty, let d = cur["pubDate"].flatMap(Self.df.date(from:)) { out.append((String(t.prefix(200)), cur["link"] ?? "", Int64(d.timeIntervalSince1970) * nsPerSec)) } }
        }
    }
    static func headlines(_ d: Data, source: String, host: String, monetary: Bool, keep: (String) -> Bool = { _ in true }) -> [NewsItem] {
        RSS.parse(d).filter { keep($0.title) }.map { x in
            var n = NewsItem(id: "rss-\(x.link)", title: x.title, country: "US", time: x.time, impact: monetary ? 1 : 2, source: source, isCalendar: false)
            if let u = URL(string: x.link), u.scheme == "https", u.host == host { n.url = x.link }
            return n
        }
    }

    private let q = DispatchQueue(label: "official.news"), session: URLSession
    private var timer: DispatchSourceTimer?, polls = 0
    private var fedItems: [NewsItem] = [], beaItems: [NewsItem] = [], news: [String: [NewsItem]] = [:], seen: Set<String>?
    public var onItems: (([NewsItem]) -> Void)?, onBreaking: ((NewsItem) -> Void)?, onState: ((FeedState) -> Void)?
    public init() { let c = URLSessionConfiguration.default; c.timeoutIntervalForRequest = 20; c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (Macintosh) CalendarClient/1.0"]; session = URLSession(configuration: c) }

    public func start() {
        q.async { [self] in
            publish()
            let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now(), repeating: 300, leeway: .seconds(5))
            t.setEventHandler { [weak self] in self?.poll() }; t.resume(); timer = t
        }
    }
    public func stop() { q.sync { timer?.cancel(); timer = nil; session.invalidateAndCancel() } }

    /// Headlines every five minutes, calendars every six hours.
    private func poll() {
        let full = polls % 72 == 0 || fedItems.isEmpty || beaItems.isEmpty; polls += 1
        let g = DispatchGroup(); var ok = 0
        func get(_ u: String, _ use: @escaping (Data) -> Void) {
            g.enter()
            session.dataTask(with: URL(string: u)!) { [weak self] d, r, _ in
                guard let self else { return g.leave() }
                self.q.async { if let d, (r as? HTTPURLResponse)?.statusCode == 200 { use(d); ok += 1 }; g.leave() }
            }.resume()
        }
        if full {
            get("https://www.federalreserve.gov/json/calendar.json") { let x = Self.fed($0); if !x.isEmpty { self.fedItems = x } }
            get("https://apps.bea.gov/API/signup/release_dates.json") { let x = Self.bea($0); if !x.isEmpty { self.beaItems = x } }
        }
        let fedHost = "www.federalreserve.gov"
        get("https://www.federalreserve.gov/feeds/press_monetary.xml") { self.news["m"] = Self.headlines($0, source: "Federal Reserve", host: fedHost, monetary: true) }
        get("https://www.federalreserve.gov/feeds/speeches.xml") { self.news["s"] = Self.headlines($0, source: "Federal Reserve", host: fedHost, monetary: false) }
        get("https://apps.bea.gov/rss/rss.xml") { self.news["b"] = Self.headlines($0, source: "BEA", host: "www.bea.gov", monetary: false) { t in ["GDP", "Gross Domestic Product", "Personal Income and Outlays", "International Trade in Goods"].contains { t.hasPrefix($0) || t.contains("(\($0)") } && !t.contains("by State") && !t.contains("by County") } }
        g.notify(queue: q) { [weak self] in
            guard let self, self.timer != nil else { return }
            self.onState?(ok > 0 ? .connected : .reconnecting("تعذر الوصول إلى المواقع الرسمية، والتقويم من النسخة المحفوظة"))
            let ids = Set(self.news.values.flatMap { $0 }.map(\.id))
            if let s = self.seen { for n in self.news["m"] ?? [] where !s.contains(n.id) && nowNs() - n.time < 3600 * nsPerSec { self.onBreaking?(n) } }
            if ok > 0 { self.seen = (self.seen ?? []).union(ids) }
            self.publish()
        }
    }
    private func publish() {
        let n = nowNs(), day = 86400 * nsPerSec
        let cal = Self.merge(fed: fedItems, bea: beaItems).filter { $0.time > n - day && $0.time < n + 60 * day }
        let head = news.values.flatMap { $0 }.filter { $0.time > n - 30 * day && $0.time <= n + 3600 * nsPerSec }.sorted { $0.time > $1.time }.prefix(15)
        onItems?((cal + head).sorted { $0.time < $1.time })
    }
}
