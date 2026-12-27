import Foundation

public enum CMECalendar {
    static let ct: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Chicago")!; return c }()

    public enum State: Equatable, Sendable {
        case open, dailyBreak, weekend, holiday(String), modified(String)
        public var nameAr: String {
            switch self {
            case .open: return "السوق مفتوح"
            case .dailyBreak: return "استراحة يومية"
            case .weekend: return "عطلة نهاية الأسبوع"
            case .holiday(let n): return "عطلة: \(n)"
            case .modified(let n): return "ساعات معدلة: \(n)"
            }
        }
        public var isTrading: Bool { switch self { case .open, .modified: return true; default: return false } }
    }
    /// Trade dates with no Globex session for metals and equity indices.
    /// Source: cmegroup.com/trading-hours, read 2026-12-27. CME finalises hours about two weeks ahead, so recheck.
    static let closed: [String: String] = ["2026-12-25": "عيد الميلاد", "2027-01-01": "رأس السنة", "2027-03-26": "الجمعة العظيمة", "2027-12-24": "عيد الميلاد"]
    /// Trade dates with an early halt. The exact minute differs by product, so the app labels the day and relies on live data.
    static let modified: [String: String] = [
        "2027-01-18": "يوم مارتن لوثر كينغ", "2027-02-15": "يوم الرؤساء", "2027-05-31": "يوم الذكرى", "2027-06-18": "جونتينث",
        "2027-07-05": "يوم الاستقلال", "2027-09-06": "عيد العمال", "2027-11-25": "عيد الشكر", "2027-11-26": "عيد الشكر",
    ]
    /// Globex day runs 17:00 to 16:00 Chicago time; it carries the date of its close.
    public static func tradeDate(_ ts: Int64) -> String {
        let d = date(ts).addingTimeInterval(7 * 3600), c = ct.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public static func state(_ ts: Int64) -> State {
        let c = ct.dateComponents([.weekday, .hour], from: date(ts))
        let wd = c.weekday!, h = c.hour! // 1 = Sunday
        if wd == 7 || (wd == 1 && h < 17) || (wd == 6 && h >= 16) { return .weekend }
        if h == 16 { return .dailyBreak }
        let td = tradeDate(ts)
        if let n = closed[td] { return .holiday(n) }
        if let n = modified[td] { return .modified(n) }
        return .open
    }
    /// Next time trading starts, at or after `ts`. Opens fall on whole hours.
    public static func nextOpen(_ ts: Int64) -> Int64 {
        if state(ts).isTrading { return ts }
        let h = 3600 * nsPerSec; var t = ts - ts % h + h
        for _ in 0..<(14 * 24) { if state(t).isTrading { return t }; t += h }
        return t
    }
    /// Whole trading hours between two times, counted up to `cap`. Weekends, breaks and holidays do not count.
    public static func tradingHours(from: Int64, to: Int64, cap: Int = 30) -> Int {
        var t = from + 1800 * nsPerSec, n = 0
        while t < to, n < cap { if state(t).isTrading { n += 1 }; t += 3600 * nsPerSec; if t - from > 14 * 86400 * nsPerSec { return cap } }
        return n
    }
    /// Start of the exchange week (Sunday 17:00 Chicago).
    public static func weekStart(_ ts: Int64) -> Int64 {
        let shifted = date(ts).addingTimeInterval(7 * 3600)
        let wd = ct.component(.weekday, from: shifted)
        // Sunday evening shifts to Monday (2). Saturday and Sunday daytime still belong to the week before.
        let back = (wd + 5) % 7
        let monday = ct.date(byAdding: .day, value: -back, to: ct.startOfDay(for: shifted))!
        let sunday = ct.date(byAdding: .day, value: -1, to: monday)!
        return Int64(ct.date(bySettingHour: 17, minute: 0, second: 0, of: sunday)!.timeIntervalSince1970) * nsPerSec
    }
}

extension SessionDef {
    /// The session window that contains `ts`, or nil. Handles sessions that cross midnight and clock changes.
    public func window(containing ts: Int64) -> (start: Int64, end: Int64)? {
        guard let zone = TimeZone(identifier: tz) else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let day = cal.startOfDay(for: date(ts))
        for off in [-1, 0] {
            guard let d = cal.date(byAdding: .day, value: off, to: day),
                  let s = cal.date(bySettingHour: startMin / 60, minute: startMin % 60, second: 0, of: d),
                  let d2 = cal.date(byAdding: .day, value: endMin <= startMin ? 1 : 0, to: d),
                  let e = cal.date(bySettingHour: endMin / 60, minute: endMin % 60, second: 0, of: d2) else { continue }
            let sn = Int64(s.timeIntervalSince1970) * nsPerSec, en = Int64(e.timeIntervalSince1970) * nsPerSec
            if ts >= sn && ts < en { return (sn, en) }
        }
        return nil
    }
}

/// Highs and lows per session, from executed trades only.
public final class SessionEngine {
    public struct Range: Codable, Sendable {
        public var id: String, start: Int64, end: Int64, high: Int, low: Int, complete: Bool
        public var highBroken = false, lowBroken = false, highRejected = false, lowRejected = false
    }
    public enum Event: Equatable { case newHigh(String, Int), newLow(String, Int), brokeHigh(String, Int), brokeLow(String, Int), rejectedHigh(String, Int), rejectedLow(String, Int) }

    public private(set) var defs: [SessionDef]
    private var win: [(start: Int64, end: Int64)?]
    private var nextCheck: [Int64]
    /// Most recent range per session id and the ones before it, newest last.
    public private(set) var ranges: [String: [Range]] = [:]
    public private(set) var coverageStart: Int64?
    public var coverageGap: Int64?

    public init(defs: [SessionDef] = SessionDef.defaults) {
        self.defs = defs + [SessionDef.fullDay]
        win = .init(repeating: nil, count: self.defs.count + 1); nextCheck = .init(repeating: 0, count: self.defs.count + 1)
    }
    public func restore(_ old: [Range]) { for r in old.sorted(by: { $0.start < $1.start }) { ranges[r.id, default: []].append(r) } }

    private func window(_ i: Int, _ ts: Int64) -> (start: Int64, end: Int64)? {
        if let w = win[i], ts >= w.start, ts < w.end { return w }
        if win[i] == nil, ts < nextCheck[i] { return nil }
        if i == defs.count {
            let s = CMECalendar.weekStart(ts)
            win[i] = (s, s + 7 * 86400 * nsPerSec - 3600 * nsPerSec) // DST weeks are re-evaluated below
            let e = CMECalendar.weekStart(s + 8 * 86400 * nsPerSec); win[i] = (s, e)
        } else {
            win[i] = defs[i].window(containing: ts)
            if win[i] == nil { nextCheck[i] = ts - ts % (60 * nsPerSec) + 60 * nsPerSec }
        }
        return win[i]
    }

    /// Returns notable events. `tolerance` in ticks: how far price must come back for a break to count as rejected.
    public func trade(ts: Int64, price: Int, tolerance: Int) -> [Event] {
        if coverageStart == nil { coverageStart = ts }
        var ev: [Event] = []
        for i in 0...defs.count {
            let id = i == defs.count ? "week" : defs[i].id
            // Finished ranges: did price trade through them?
            if var list = ranges[id], !list.isEmpty {
                var changed = false
                for j in max(0, list.count - 2)..<list.count where ts >= list[j].end {
                    let latest = j == list.count - 1 || (j == list.count - 2 && ts < list[list.count - 1].end)
                    guard latest else { continue }
                    if price > list[j].high { if !list[j].highBroken { list[j].highBroken = true; changed = true; ev.append(.brokeHigh(id, list[j].high)) } else if list[j].highRejected { list[j].highRejected = false; changed = true } }
                    else if list[j].highBroken, !list[j].highRejected, price <= list[j].high - tolerance { list[j].highRejected = true; changed = true; ev.append(.rejectedHigh(id, list[j].high)) }
                    if price < list[j].low { if !list[j].lowBroken { list[j].lowBroken = true; changed = true; ev.append(.brokeLow(id, list[j].low)) } else if list[j].lowRejected { list[j].lowRejected = false; changed = true } }
                    else if list[j].lowBroken, !list[j].lowRejected, price >= list[j].low + tolerance { list[j].lowRejected = true; changed = true; ev.append(.rejectedLow(id, list[j].low)) }
                }
                if changed { ranges[id] = list }
            }
            guard let w = window(i, ts) else { continue }
            // A range restored from the log has the same start and is continued, not duplicated.
            let last = ranges[id]?.last
            if last?.start != w.start {
                let ok = coverageStart! <= w.start && (coverageGap ?? 0) < w.start
                ranges[id, default: []].append(Range(id: id, start: w.start, end: w.end, high: price, low: price, complete: ok))
                if ranges[id]!.count > 6 { ranges[id]!.removeFirst() }
            } else {
                let k = ranges[id]!.count - 1
                if price > last!.high { ranges[id]![k].high = price; ev.append(.newHigh(id, price)) }
                if price < last!.low { ranges[id]![k].low = price; ev.append(.newLow(id, price)) }
            }
        }
        return ev
    }
    public func markGap(_ ts: Int64) {
        coverageGap = ts
        for (id, l) in ranges { if let r = l.last, ts >= r.start, ts < r.end { ranges[id]![l.count - 1].complete = false } }
    }

    public func nameAr(_ id: String) -> String {
        switch id { case "week": return "الأسبوع الحالي"; case "prevday": return "اليوم السابق"; case "prevweek": return "الأسبوع السابق"
        default: return defs.first { $0.id == id }?.nameAr ?? id }
    }
    /// Latest finished range for an id.
    public func finished(_ id: String, now: Int64) -> Range? { ranges[id]?.last { $0.end <= now } }
    public func running(_ id: String, now: Int64) -> Range? { ranges[id]?.last { $0.start <= now && now < $0.end } }

    func snapshot(_ r: Range, name: String, id: String, symbol: Symbol, now: Int64) -> SessionRange {
        let act = now < r.end
        func st(_ b: Bool, _ rej: Bool) -> BreakState { act ? .running : (b ? (rej ? .rejected : .broken) : .none) }
        return SessionRange(id: id, nameAr: name, start: r.start, end: r.end, high: symbol.price(r.high), low: symbol.price(r.low),
                            highState: st(r.highBroken, r.highRejected), lowState: st(r.lowBroken, r.lowRejected), complete: r.complete, active: act)
    }
    public func table(symbol: Symbol, now: Int64) -> (main: [SessionRange], extended: [SessionRange]) {
        var main: [SessionRange] = []
        for d in defs { if let r = ranges[d.id]?.last { main.append(snapshot(r, name: d.nameAr, id: d.id, symbol: symbol, now: now)) } }
        if let days = ranges["day"], let last = days.last {
            // While a day runs, the previous day is the one before it; between days it is the one before the last finished day.
            if days.count > 1, CMECalendar.tradingHours(from: days[days.count - 2].end, to: last.start) < 3 { main.append(snapshot(days[days.count - 2], name: "اليوم السابق", id: "prevday", symbol: symbol, now: max(now, last.start))) }
        }
        var ext: [SessionRange] = []
        if let w = ranges["week"], let last = w.last {
            ext.append(snapshot(last, name: "الأسبوع الحالي", id: "week", symbol: symbol, now: now))
            if w.count > 1 { ext.append(snapshot(w[w.count - 2], name: "الأسبوع السابق", id: "prevweek", symbol: symbol, now: now)) }
        }
        return (main, ext)
    }
}

/// Candle countdowns. `exchangeNow` must come from the data clock, not from a free-running timer.
public enum CandleTimer {
    public static let frames: [(label: String, seconds: Int64)] = [("1د", 60), ("2د", 120), ("5د", 300), ("15د", 900), ("30د", 1800), ("1س", 3600)]
    public static func remaining(_ seconds: Int64, exchangeNow: Int64) -> Int64 {
        let len = seconds * nsPerSec
        return (len - exchangeNow % len + nsPerSec - 1) / nsPerSec
    }
    public static func text(_ s: Int64) -> String { String(format: "%02d:%02d", s / 60, s % 60) }
}
