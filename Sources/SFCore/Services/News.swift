import Foundation

/// FinancialJuice News API client (account2.financialjuice.com/developers/docs). Headlines and calendar, read only.
public final class FinancialJuiceClient: NSObject, URLSessionWebSocketDelegate {
    public enum Channel: String, Codable, CaseIterable, Sendable { case calendar, news, both }
    private let key: String, channel: Channel
    private let base: URL
    private var session: URLSession!
    private var ws: URLSessionWebSocketTask?
    private let q = DispatchQueue(label: "news")
    private var attempt = 0, stopped = false
    private var seq: [String: Int64] = [:]
    private var items: [String: NewsItem] = [:]
    public var onItems: (([NewsItem]) -> Void)?
    public var onBreaking: ((NewsItem) -> Void)?
    public var onState: ((FeedState) -> Void)?

    public init(key: String, channel: Channel, base: URL = URL(string: "https://stream.financialjuice.com")!) {
        self.key = key; self.channel = channel; self.base = base
        super.init()
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 60
        let oq = OperationQueue(); oq.underlyingQueue = q
        session = URLSession(configuration: c, delegate: self, delegateQueue: oq)
    }
    public func start() { q.async { self.connect(); if self.channel != .news { self.loadCalendar() } } }
    public func stop() { q.async { self.stopped = true; self.ws?.cancel(); self.session.invalidateAndCancel() } }

    private func loadCalendar() {
        var r = URLRequest(url: URL(string: "/v1/calendar?country=US&impact=1,2", relativeTo: base)!)
        r.setValue(key, forHTTPHeaderField: "X-API-Key")
        session.dataTask(with: r) { [weak self] d, resp, _ in
            guard let self, let d, (resp as? HTTPURLResponse)?.statusCode == 200,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let a = o["data"] as? [[String: Any]] else { return }
            for x in a { if let n = Self.calendar(x) { self.items[n.id] = n } }
            self.publish()
        }.resume()
    }
    private func connect() {
        guard !stopped else { return }
        onState?(attempt == 0 ? .connecting : .reconnecting("المحاولة \(attempt)"))
        var u = URLComponents(url: base.appendingPathComponent("v1/stream"), resolvingAgainstBaseURL: false)!
        u.scheme = base.scheme == "http" ? "ws" : "wss"
        var qi: [URLQueryItem] = []
        if channel != .both { qi.append(.init(name: "channel", value: channel.rawValue)) }
        if !seq.isEmpty { qi.append(.init(name: "since", value: seq.map { "\($0.key):\($0.value)" }.sorted().joined(separator: ","))) }
        u.queryItems = qi.isEmpty ? nil : qi
        var r = URLRequest(url: u.url!); r.setValue(key, forHTTPHeaderField: "X-API-Key")
        let t = session.webSocketTask(with: r); ws = t; t.resume(); receive(t)
    }
    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] res in
            guard let self else { return }
            self.q.async {
                guard t === self.ws, !self.stopped else { return }
                switch res {
                case .success(let m):
                    if case .string(let s) = m { self.message(Data(s.utf8)) } else if case .data(let d) = m { self.message(d) }
                    self.receive(t)
                case .failure(let e): self.closed(t.closeCode.rawValue, e.localizedDescription)
                }
            }
        }
    }
    private func closed(_ code: Int, _ why: String) {
        ws = nil
        // Documented as permanent until the key, plan or allow-list changes.
        if [4001, 4002, 4003, 4030].contains(code) { onState?(.failed("رفض الخادم الاتصال، الرمز \(code)")); return }
        attempt += 1; onState?(.reconnecting(why))
        q.asyncAfter(deadline: .now() + min(30, pow(2, Double(min(attempt, 5)))) + Double.random(in: 0...1)) { [weak self] in self?.connect() }
    }
    static let iso = ISO8601DateFormatter()
    static func num(_ v: Any?) -> Int64? { (v as? NSNumber)?.int64Value }
    static func str(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(300)) } }
    static func calendar(_ x: [String: Any]) -> NewsItem? {
        guard let id = num(x["id"]), let t = str(x["title"]), let d = str(x["timeUtc"]).flatMap(iso.date(from:)) else { return nil }
        return NewsItem(id: "c\(id)", title: t, country: str(x["country"]) ?? "", time: Int64(d.timeIntervalSince1970) * nsPerSec, impact: Int(num(x["impact"]) ?? 3),
                        actual: str(x["actual"]), forecast: str(x["forecast"]), previous: str(x["previous"]), source: "FinancialJuice", isCalendar: true)
    }
    static func headline(_ x: [String: Any]) -> NewsItem? {
        guard let id = num(x["id"]), let t = str(x["title"]), let d = str(x["datePublished"]).flatMap(iso.date(from:)) else { return nil }
        let high = x["breaking"] as? Bool == true || num(x["level"]) == 3
        return NewsItem(id: "n\(id)", title: t, country: "", time: Int64(d.timeIntervalSince1970) * nsPerSec, impact: high ? 1 : 3, source: "FinancialJuice", isCalendar: false)
    }
    func message(_ d: Data) {
        guard let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let type = m["type"] as? String else { return }
        switch type {
        case "hello":
            attempt = 0; onState?(.connected)
            for (k, v) in m["seq"] as? [String: Any] ?? [:] where seq[k] == nil { seq[k] = Self.num(v) }
        case "news", "calendar":
            if let s = Self.num(m["seq"]) { seq[type] = s }
            guard let x = m["data"] as? [String: Any] else { return }
            if m["event"] as? String == "deleted" { if let id = Self.num(x["id"]) { items["\(type == "news" ? "n" : "c")\(id)"] = nil } }
            else if let n = type == "news" ? Self.headline(x) : Self.calendar(x), type == "news" || n.country == "US" {
                let released = n.isCalendar && n.actual != nil && items[n.id]?.actual == nil
                items[n.id] = n
                if n.impact == 1, !n.isCalendar || released { onBreaking?(n) }
            }
            publish()
        case "resync": if channel != .news { loadCalendar() }
        default: break
        }
    }
    private func publish() {
        let n = nowNs()
        items = items.filter { $0.value.time > n - 24 * 3600 * nsPerSec }
        onItems?(items.values.sorted { $0.time < $1.time })
    }
}

/// Levels the user exported from a service they subscribe to (for example SpotGamma). CSV: instrument,name,price
public enum LevelImport {
    public enum Failure: Error, LocalizedError { case empty, line(Int)
        public var errorDescription: String? { switch self { case .empty: return "الملف فارغ"; case .line(let n): return "السطر \(n) غير صالح. الصيغة: instrument,name,price" } } }
    public static func parse(_ text: String) throws -> [ExternalLevel] {
        var out: [ExternalLevel] = []
        for (i, l) in text.split(whereSeparator: \.isNewline).enumerated() {
            let f = l.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\""))) }
            if i == 0, f.first?.lowercased() == "instrument" { continue }
            guard f.count == 3, !f[0].isEmpty, let p = Double(f[2]), p > 0, p.isFinite else { throw Failure.line(i + 1) }
            out.append(ExternalLevel(instrument: f[0].uppercased(), name: String(f[1].prefix(40)), price: p))
        }
        if out.isEmpty { throw Failure.empty }
        return Array(out.prefix(200))
    }
}

/// Rolling correlation of one minute returns. Shown only with enough samples; never assumed constant.
public final class IntermarketEngine {
    private var closes: [String: [Int64: Double]] = [:]
    public init() {}
    public func add(_ name: String, close: Double, minute: Int64) {
        closes[name, default: [:]][minute] = close
        if closes[name]!.count > 400 { let cut = minute - 300 * 60 * nsPerSec; closes[name] = closes[name]!.filter { $0.key > cut } }
    }
    public func snapshot(against bars: [Bar], minSamples: Int = 60) -> [RelatedMarket] {
        let own = Dictionary(bars.suffix(241).map { ($0.start, Double($0.close)) }, uniquingKeysWith: { a, _ in a })
        return closes.compactMap { name, c in
            let t = c.keys.sorted(); guard let first = t.first, let last = t.last, c[first]! != 0 else { return nil }
            var x: [Double] = [], y: [Double] = []
            for m in t { let p = m - 60 * nsPerSec; if let a = c[p], let b = c[m], let oa = own[p], let ob = own[m], a != 0, oa != 0 { x.append(b / a - 1); y.append(ob / oa - 1) } }
            return RelatedMarket(id: name, changePct: (c[last]! / c[first]! - 1) * 100, correlation: x.count >= minSamples ? Self.corr(x, y) : nil, samples: x.count)
        }.sorted { $0.id < $1.id }
    }
    static func corr(_ x: [Double], _ y: [Double]) -> Double? {
        let n = Double(x.count), mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
        var a = 0.0, b = 0.0, c = 0.0
        for i in x.indices { a += (x[i] - mx) * (y[i] - my); b += (x[i] - mx) * (x[i] - mx); c += (y[i] - my) * (y[i] - my) }
        return b > 0 && c > 0 ? a / (b * c).squareRoot() : nil
    }
}
