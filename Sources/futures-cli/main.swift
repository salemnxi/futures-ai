import Foundation
import SFCore

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
func opt(_ n: String) -> String? { args.firstIndex(of: "--" + n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
func files(_ n: String) -> [URL] { guard let i = args.firstIndex(of: "--" + n) else { return [] }; return args[(i + 1)...].prefix { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) } }
func die(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }
let usage = """
futures-cli backtest --symbol GC|NQ (--files a.dbn b.dbn … | --sim DAYS [--seed N] [--random-walk]) [--calibrate] [--news calendar.csv] [--commission 2.5] [--slippage 1]
futures-cli bench [--symbol GC|NQ] [--seconds 3600]
futures-cli soak  [--minutes 1] [--days 3]    (stability: long replay and repeated reconnects; set FUTURES_HOME to a test folder)
futures-cli cost  --symbol GC --contract GCG7 --schema mbo --start 2026-12-01 --end 2026-12-20    (asks Databento for a price; downloads nothing)
futures-cli fetch (same options) --max-usd 5 --out file.dbn    (downloads only if the quoted price is not above --max-usd)
"""

func calendarCSV(_ u: URL) throws -> [NewsItem] {
    let f = ISO8601DateFormatter()
    return try String(contentsOf: u, encoding: .utf8).split(whereSeparator: \.isNewline).enumerated().compactMap { i, l in
        let p = l.split(separator: ",", maxSplits: 1); guard p.count == 2, let d = f.date(from: String(p[0])) else { return nil }
        return NewsItem(id: "\(i)", title: String(p[1]), country: "US", time: Int64(d.timeIntervalSince1970) * nsPerSec, impact: 1, source: u.lastPathComponent, isCalendar: true)
    }
}
func symbolArg() -> Symbol { Symbol(rawValue: (opt("symbol") ?? "GC").uppercased()) ?? { die("--symbol GC or NQ") }() }

func databento(_ path: String, _ q: [String: String]) async throws -> URLRequest {
    guard let k = Keychain.get(SecretID.databento.rawValue) else { die("No Databento key in the Keychain. Add it in the app settings.") }
    var c = URLComponents(string: "https://hist.databento.com/v0/\(path)")!
    c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }.sorted { $0.name < $1.name }
    var r = URLRequest(url: c.url!); r.setValue("Basic " + Data("\(k):".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization"); return r
}
func query() -> [String: String] {
    guard let c = opt("contract"), let s = opt("start"), let e = opt("end") else { die(usage) }
    return ["dataset": "GLBX.MDP3", "symbols": c, "stype_in": "raw_symbol", "schema": opt("schema") ?? "mbo", "start": s, "end": e]
}
func cost() async throws -> Double {
    var q = query(); q["mode"] = "historical-streaming"
    let (d, r) = try await URLSession.shared.data(for: databento("metadata.get_cost", q))
    guard (r as? HTTPURLResponse)?.statusCode == 200, let v = Double(String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { die("Databento: " + Redact.clean(String(decoding: d.prefix(400), as: UTF8.self))) }
    return v
}

switch args.first {
case "backtest":
    let s = symbolArg()
    let f = files("files")
    let data: DataSet
    if !f.isEmpty { data = .dbn(f) }
    else if let d = opt("sim").flatMap(Int.init) { data = .simulated(days: d, seed: UInt64(opt("seed") ?? "7") ?? 7, start: Int64(ISO8601DateFormatter().date(from: "2026-09-13T22:00:00Z")!.timeIntervalSince1970) * nsPerSec, trends: !args.contains("--random-walk")) }
    else { die(usage) }
    var c = EngineConfig.defaults(s)
    if let x = opt("commission").flatMap(Double.init) { c.commissionPerSide = x }
    if let x = opt("slippage").flatMap(Int.init) { c.slippageTicks = x }
    let b = Backtester(symbol: s, data: data)
    do {
        if let n = opt("news") { b.news = try calendarCSV(URL(fileURLWithPath: n)) }
        let (r, all) = try b.report(base: c, calibrate: args.contains("--calibrate"), progress: { print("·", $0) })
        let u = try Backtester.save(r)
        print("\(s.rawValue) \(r.kind.rawValue) \(r.firstDate)…\(r.lastDate)  calibration \(r.calibrationDays)d  embargo \(r.embargoDays)d  test \(r.testDays)d")
        print("all days meanR \(Fmt.number(all.isEmpty ? 0 : all.reduce(0) { $0 + $1.r } / Double(all.count), 3)) sum \(Fmt.number(all.reduce(0) { $0 + $1.r }, 2))")
        print("scenarios filled (all days): \(all.count)  test: \(r.trades)  missed: \(r.missedEntries)  off-tick prices rejected: \(r.rejectedPrices)")
        for x in [r.overall] + r.byStrategy + r.bySession + r.byRegime + r.byNews {
            print(x.id.padding(toLength: 24, withPad: " ", startingAt: 0), "n=\(x.n)", "target-first=\(x.targetFirst)", "meanR=\(x.meanR.map { Fmt.number($0, 3) } ?? "-")", "median min=\(x.medianMinutes.map { Fmt.number($0, 1) } ?? "-")", x.sufficient ? "" : "(sample too small)")
        }
        r.notes.forEach { print("!", $0) }
        print("saved:", u.path)
    } catch { die("\(error.localizedDescription)") }
case "bench":
    let s = symbolArg(), secs = Int(opt("seconds") ?? "3600") ?? 3600
    let m = SimMarket(s, seed: 1), t0 = Int64(1_789_336_800) * nsPerSec
    var ev = m.snapshot(ts: t0)
    for i in 1...(secs * 10) { ev += m.step(ts: t0 + Int64(i) * 100_000_000, dt: 0.1) }
    let e = MarketEngine(symbol: s); e.setSource(SourceInfo(provider: "bench", contract: "SIM", kind: .simulated, hasMBO: true))
    let a = DispatchTime.now().uptimeNanoseconds; e.process(ev)
    let el = Double(DispatchTime.now().uptimeNanoseconds - a) / 1e9
    var snap: [Double] = []
    for _ in 0..<200 { let x = DispatchTime.now().uptimeNanoseconds; _ = e.snapshot(); snap.append(Double(DispatchTime.now().uptimeNanoseconds - x) / 1e6) }
    snap.sort()
    print("events \(ev.count)  time \(Fmt.number(el, 2)) s  rate \(Fmt.number(Double(ev.count) / el, 0))/s  snapshot p50 \(Fmt.number(snap[100], 2)) ms p99 \(Fmt.number(snap[198], 2)) ms")
case "soak":
    func mb() -> Double { var i = rusage_info_v2(); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) } }; return Double(i.ri_phys_footprint) / 1_048_576 }
    let days = Int(opt("days") ?? "3") ?? 3
    print("start \(Fmt.number(mb(), 0)) MB")
    let e = MarketEngine(symbol: symbolArg()); e.setSource(SourceInfo(provider: "soak", contract: "SIM", kind: .simulated, hasMBO: true))
    let sm = SimMarket(symbolArg(), seed: 5), t0 = Int64(1_789_336_800) * nsPerSec; e.process(sm.snapshot(ts: t0))
    for d in 0..<days { autoreleasepool { for i in 1...86400 { e.process(sm.step(ts: t0 + Int64(d * 86400 + i) * nsPerSec, dt: 1)) } }; print("replayed day \(d + 1): \(Fmt.number(mb(), 0)) MB, orders \(e.book.orders.count), orphans \(e.book.orphanCount)") }
    var set = AppSettings(); set.source = .demo; let hub = Hub(settings: set); var n = 0, bad = 0, worst = 0.0, last = Date(); let lk = NSLock()
    hub.onOutput = { o in lk.lock(); n += 1; worst = max(worst, Date().timeIntervalSince(last)); last = Date(); if o.markets[.GC]?.quality.ok != true { bad += 1 }; lk.unlock() }
    hub.start(); let end = Date().addingTimeInterval((Double(opt("minutes") ?? "1") ?? 1) * 60); var k = 0
    var cpu0 = clock()
    while Date() < end { Thread.sleep(forTimeInterval: 10); k += 1; lk.lock(); print("live \(k * 10)s: \(Fmt.number(mb(), 0)) MB, cpu \(Fmt.number(Double(clock() - cpu0) / Double(CLOCKS_PER_SEC) * 10, 1))%, updates \(n), not ready \(bad), longest pause \(Fmt.number(worst, 2)) s"); worst = 0; lk.unlock(); cpu0 = clock()
        if k % 2 == 0 { set.bridgePort += 1; hub.apply(set); print("  reconnect") } }
    hub.stop()
case "default-settings": print(String(decoding: try JSONEncoder().encode(AppSettings()), as: UTF8.self))
case "cost":
    let v = try await cost(); print("Databento quote: $\(Fmt.number(v, 4))")
case "fetch":
    guard let max = opt("max-usd").flatMap(Double.init), let out = opt("out") else { die(usage) }
    let v = try await cost(); print("Databento quote: $\(Fmt.number(v, 4))")
    guard v <= max else { die("Above --max-usd \(max). Nothing downloaded.") }
    var q = query(); q["encoding"] = "dbn"; q["compression"] = "none"
    let (tmp, r) = try await URLSession.shared.download(for: databento("timeseries.get_range", q))
    guard (r as? HTTPURLResponse)?.statusCode == 200 else { die("Databento returned \((r as? HTTPURLResponse)?.statusCode ?? 0)") }
    try FileManager.default.moveItem(at: tmp, to: URL(fileURLWithPath: out)); print("saved:", out)
default: print(usage)
}
