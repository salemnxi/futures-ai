import Foundation

/// A free reference price. It is never the futures contract, has no trades or depth, and never reaches the engines.
public struct FreeQuote: Codable, Sendable, Equatable {
    public var symbol: Symbol, price: Double
    public var changePct: Double?
    /// What the number is, in the user's words.
    public var instrument: String
    public var source: String
    public var sourceTime: Int64, received: Int64
    public var error: String?
}
/// High, low and close of the last finished day, from the same free source as the price.
public struct FreeLevels: Codable, Sendable, Equatable {
    public var symbol: Symbol, high: Double, low: Double, close: Double
    public var day: String, source: String
}
public final class FreeQuotes {
    public var onLevels: ((FreeLevels) -> Void)?
    public var onQuote: ((FreeQuote) -> Void)?, onError: ((Symbol, String) -> Void)?
    private let q = DispatchQueue(label: "free.quotes"), session: URLSession, key: String?, goldKey: String?
    private var nextLevels: [Symbol: Int64] = [:]
    private var timer: DispatchSourceTimer?, next: [Symbol: Int64] = [:]
    /// `key`: the user's own free Twelve Data key, needed only for Nasdaq.
    public init(key: String?, goldKey: String? = nil) { self.key = key; self.goldKey = goldKey; let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 15; session = URLSession(configuration: c) }
    public func start() {
        q.async { [self] in
            if key == nil { onError?(.NQ, "أضف مفتاح Twelve Data المجاني من الإعدادات") }
            let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now(), repeating: 5)
            t.setEventHandler { [weak self] in self?.tick() }; t.resume(); timer = t
        }
    }
    public func stop() { q.sync { timer?.cancel(); timer = nil; session.invalidateAndCancel() } }

    /// Seconds between requests. The gold service bans rapid calls; the Nasdaq plan allows 800 a day.
    static func interval(_ s: Symbol, _ t: Int64) -> Int64 {
        if s == .GC { return CMECalendar.state(t).isTrading ? 30 : 300 }
        let c = OfficialNews.ny.dateComponents([.weekday, .hour, .minute], from: date(t)), m = c.hour! * 60 + c.minute!
        return (2...6).contains(c.weekday!) && m >= 565 && m <= 965 ? 60 : 1800
    }
    /// The last exchange day that has finished. Spot gold keeps nearly the same hours as the contract.
    static func finishedDay(_ t: Int64) -> (start: Int64, end: Int64)? {
        for k in 0..<10 {
            if let w = SessionDef.fullDay.window(containing: t - Int64(k) * 86400 * nsPerSec), w.end <= t, CMECalendar.state(w.start + 6 * 3600 * nsPerSec).isTrading { return w }
        }
        return nil
    }
    /// Once an hour. The free gold plan allows ten of these requests an hour.
    private func levels(_ n: Int64) {
        for s in Symbol.allCases where n >= nextLevels[s] ?? 0 {
            guard let k = s == .GC ? goldKey : key else { continue }
            nextLevels[s] = n + 3600 * nsPerSec
            var r: URLRequest, day = ""
            if s == .GC {
                guard let w = Self.finishedDay(n) else { continue }
                day = Fmt.arabicDay(w.end)
                r = URLRequest(url: URL(string: "https://api.gold-api.com/ohlc/XAU?startTimestamp=\(w.start / nsPerSec)&endTimestamp=\(w.end / nsPerSec)")!); r.setValue(k, forHTTPHeaderField: "x-api-key")
            } else { r = URLRequest(url: URL(string: "https://api.twelvedata.com/time_series?symbol=QQQ&interval=1day&outputsize=2")!); r.setValue("apikey \(k)", forHTTPHeaderField: "Authorization") }
            session.dataTask(with: r) { [weak self] d, resp, _ in
                guard let self else { return }
                self.q.async {
                    guard self.timer != nil else { return }
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 200, let d, let l = s == .GC ? Self.goldDay(d, day) : Self.qqqDay(d, nowNs()) { self.onLevels?(l) }
                    else { self.nextLevels[s] = nowNs() + 900 * nsPerSec; if s == .GC, code == 401 || code == 403 { self.onError?(s, "رُفض مفتاح gold-api.com") } }
                }
            }.resume()
        }
    }
    static func goldDay(_ d: Data, _ day: String) -> FreeLevels? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        func v(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue ?? (o[k] as? String).flatMap(Double.init) }
        guard let h = v("high"), let l = v("low"), let c = v("close"), l > 0, h >= l, c >= l, c <= h else { return nil }
        return FreeLevels(symbol: .GC, high: h, low: l, close: c, day: day, source: "gold-api.com")
    }
    /// Newest row whose session has closed in New York.
    static func qqqDay(_ d: Data, _ t: Int64) -> FreeLevels? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let a = o["values"] as? [[String: Any]] else { return nil }
        for x in a {
            func v(_ k: String) -> Double? { (x[k] as? String).flatMap(Double.init) }
            guard let s = x["datetime"] as? String, let h = v("high"), let l = v("low"), let c = v("close"), l > 0, h >= l, c >= l, c <= h else { continue }
            let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }; guard p.count == 3 else { continue }
            let end = OfficialNews.at(p[0], p[1], p[2], 16, 15)
            if end <= t { return FreeLevels(symbol: .NQ, high: h, low: l, close: c, day: Fmt.arabicDay(end - 6 * 3600 * nsPerSec), source: "Twelve Data") }
        }
        return nil
    }
    private func tick() {
        let n = nowNs()
        levels(n)
        for s in Symbol.allCases where n >= next[s] ?? 0 {
            if s == .NQ && key == nil { continue }
            next[s] = n + Self.interval(s, n) * nsPerSec
            var r = URLRequest(url: URL(string: s == .GC ? "https://api.gold-api.com/price/XAU" : "https://api.twelvedata.com/quote?symbol=QQQ")!)
            if s == .NQ { r.setValue("apikey \(key!)", forHTTPHeaderField: "Authorization") }
            session.dataTask(with: r) { [weak self] d, resp, e in
                guard let self else { return }
                self.q.async {
                    guard self.timer != nil else { return }
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 200, let d, let x = s == .GC ? Self.gold(d, nowNs()) : Self.qqq(d, nowNs()) { self.onQuote?(x) }
                    else { self.next[s] = nowNs() + 60 * nsPerSec; self.onError?(s, code == 401 || Self.badKey(d) ? "رُفض مفتاح Twelve Data" : code == 429 ? "انتهى حد الطلبات المجانية" : "تعذر الوصول إلى المصدر المجاني") }
                }
            }.resume()
        }
    }
    static func badKey(_ d: Data?) -> Bool { (d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["code"] as? Int == 401 }
    static func gold(_ d: Data, _ recv: Int64) -> FreeQuote? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o["symbol"] as? String == "XAU", o["currency"] as? String == "USD", let p = (o["price"] as? NSNumber)?.doubleValue, p > 0, p.isFinite,
              let t = (o["updatedAt"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }) else { return nil }
        return FreeQuote(symbol: .GC, price: p, changePct: nil, instrument: "أونصة الذهب الفورية XAU/USD", source: "gold-api.com", sourceTime: Int64(t.timeIntervalSince1970) * nsPerSec, received: recv)
    }
    static func qqq(_ d: Data, _ recv: Int64) -> FreeQuote? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o["symbol"] as? String == "QQQ", let p = (o["close"] as? String).flatMap(Double.init), p > 0, p.isFinite,
              let t = (o["last_quote_at"] as? NSNumber ?? o["timestamp"] as? NSNumber)?.int64Value else { return nil }
        let c = (o["previous_close"] as? String).flatMap(Double.init).flatMap { $0 > 0 ? (p / $0 - 1) * 100 : nil }
        return FreeQuote(symbol: .NQ, price: p, changePct: c, instrument: "صندوق QQQ الذي يتبع ناسداك 100", source: "Twelve Data", sourceTime: t * nsPerSec, received: recv)
    }
}
