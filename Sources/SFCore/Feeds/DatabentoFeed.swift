import Foundation
import Network
import CryptoKit

/// Read-only market data from Databento's live gateway (Raw API over TCP). There is no order entry in this protocol.
/// Protocol reference: databento.com/docs/api-reference-live
public final class DatabentoFeed: MarketFeed {
    public struct Options {
        public var host = "glbx-mdp3.lsg.databento.com"
        public var port: UInt16 = 13000
        public var dataset = "GLBX.MDP3"
        /// Volume-ranked continuous symbols: the front month by volume, chosen by the provider when a session starts.
        public var symbols: [Symbol: String] = [.GC: "GC.v.0", .NQ: "NQ.v.0"]
        /// CME-listed proxies: silver, S&P 500, 10-year note, 30-day fed funds.
        public var related = ["SI.v.0", "ES.v.0", "ZN.v.0", "ZQ.v.0"]
        public var mbo = true
        public var backfillHours: Double = 23.5
        public init() {}
    }
    private let key: String
    private let opt: Options
    private let q = DispatchQueue(label: "databento.feed", qos: .userInitiated)
    private var conn: NWConnection?
    private var sink: FeedSink?
    private var stopped = true
    private var attempt = 0
    private var generation = 0
    private var watchdog: DispatchSourceTimer?

    // Per session state
    private var text = Data()
    private var phase = 0 // 0 wait cram, 1 wait auth, 2 binary
    private var decoder = DBNDecoder()
    private var conv: [Symbol: DBNConverter] = [:]
    private var inst: [UInt32: Symbol] = [:]
    private var relatedInst: [UInt32: String] = [:]
    private var backfilling: [Symbol: Bool] = [:]
    private var lastTradeRecv: [Symbol: Int64] = [:]
    private var lastBytes: Int64 = 0
    private var sessionStart: Int64 = 0

    public init(key: String, options: Options = Options()) { self.key = key; self.opt = options }

    public static func authLine(challenge: String, key: String, dataset: String) -> String {
        let digest = SHA256.hash(data: Data("\(challenge)|\(key)".utf8)).map { String(format: "%02x", $0) }.joined()
        return "auth=\(digest)-\(key.suffix(5))|dataset=\(dataset)|encoding=dbn|compression=none|ts_out=0|client=FuturesAI 1.0|heartbeat_interval_s=10\n"
    }

    public func start(_ sink: FeedSink) { q.async { self.sink = sink; self.stopped = false; self.attempt = 0; self.connect() } }
    public func stop() { q.sync { stopped = true; generation += 1; watchdog?.cancel(); conn?.cancel(); conn = nil } }

    private func connect() {
        guard !stopped else { return }
        generation += 1
        let gen = generation
        text.removeAll(); phase = 0; decoder = DBNDecoder(); inst = [:]; relatedInst = [:]; lastTradeRecv = [:]
        for s in Symbol.allCases { conv[s] = DBNConverter(symbol: s, tradesFromMBO: false); backfilling[s] = true }
        sink?.state(attempt == 0 ? .connecting : .reconnecting("المحاولة \(attempt)"))
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true; tcp.connectionTimeout = 10; tcp.enableKeepalive = true
        let c = NWConnection(host: .init(opt.host), port: .init(rawValue: opt.port)!, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self, gen == self.generation else { return }
            switch st {
            case .ready: self.lastBytes = nowNs(); self.receive(c, gen)
            case .failed(let e): self.retry("\(e.localizedDescription)", gen)
            case .waiting(let e): self.retry("\(e.localizedDescription)", gen)
            default: break
            }
        }
        c.start(queue: q)
        watchdog?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.watch(gen) }
        t.resume(); watchdog = t
    }

    private func watch(_ gen: Int) {
        guard gen == generation else { return }
        let n = nowNs()
        // Heartbeats are requested every 10 s, so 30 s of silence is a dead link.
        if lastBytes > 0, n - lastBytes > 30 * nsPerSec { return retry("لا توجد استجابة من الخادم", gen) }
        for s in Symbol.allCases where phase == 2 && backfilling[s] == true {
            // Catch-up trades arrive continuously; five quiet seconds after the last one means the replay ended.
            if let l = lastTradeRecv[s], n - l > 5 * nsPerSec { endBackfill(s) }
        }
        // Continuous symbols are not remapped inside a session, so reconnect once per exchange day after the daily break.
        if phase == 2, n - sessionStart > 3600 * nsPerSec, CMECalendar.state(n) == .dailyBreak, CMECalendar.state(n + 60 * nsPerSec).isTrading { attempt = 0; retry("تجديد يومي للعقد", gen) }
    }
    private func endBackfill(_ s: Symbol) {
        guard backfilling[s] == true else { return }
        backfilling[s] = false
        let n = nowNs()
        sink?.events(s, [MarketEvent(ts: n, recv: n, kind: .backfill(false))])
    }

    private func retry(_ why: String, _ gen: Int) {
        guard !stopped, gen == generation else { return }
        generation += 1
        conn?.cancel(); conn = nil; watchdog?.cancel()
        attempt += 1
        sink?.state(.reconnecting(why))
        for s in Symbol.allCases { let n = nowNs(); sink?.events(s, [MarketEvent(ts: n, recv: 0, kind: .gap(why))]) }
        let delay = min(60, pow(2, Double(min(attempt, 6)))) * Double.random(in: 0.8...1.2)
        q.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }
    private func fail(_ why: String) { stopped = true; generation += 1; watchdog?.cancel(); conn?.cancel(); conn = nil; sink?.state(.failed(why)) }

    private func receive(_ c: NWConnection, _ gen: Int) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, err in
            guard let self, gen == self.generation else { return }
            if let d, !d.isEmpty { self.lastBytes = nowNs(); self.handle(d, c, gen) }
            guard gen == self.generation else { return }
            if let err { return self.retry(err.localizedDescription, gen) }
            if done { return self.retry("أغلق الخادم الاتصال", gen) }
            self.receive(c, gen)
        }
    }
    private func send(_ c: NWConnection, _ s: String) { c.send(content: Data(s.utf8), completion: .contentProcessed { _ in }) }

    private func handle(_ d: Data, _ c: NWConnection, _ gen: Int) {
        if phase == 2 { return binary(d, gen) }
        text.append(d)
        while phase < 2, let nl = text.firstIndex(of: 10) {
            let line = String(decoding: text[text.startIndex..<nl], as: UTF8.self)
            text = Data(text[(nl + 1)...])
            if phase == 0, line.hasPrefix("cram=") {
                send(c, Self.authLine(challenge: String(line.dropFirst(5)), key: key, dataset: opt.dataset)); phase = 1
            } else if phase == 1 {
                let f = Dictionary(line.split(separator: "|").compactMap { p -> (String, String)? in
                    let kv = p.split(separator: "=", maxSplits: 1); return kv.count == 2 ? (String(kv[0]), String(kv[1])) : nil }, uniquingKeysWith: { a, _ in a })
                // A rejected key will not fix itself: stop instead of hammering the gateway.
                guard f["success"] == "1" else { return fail(f["error"] ?? "رُفض المفتاح") }
                subscribe(c); phase = 2; sessionStart = nowNs(); attempt = 0
                sink?.state(.connected)
                for s in Symbol.allCases { let n = nowNs(); sink?.events(s, [MarketEvent(ts: 0, recv: n, kind: .backfill(true)), MarketEvent(ts: 0, recv: n, kind: .clearBook)]) }
            }
        }
        if phase == 2, !text.isEmpty { let rest = text; text.removeAll(); binary(rest, gen) }
    }
    private func subscribe(_ c: NWConnection) {
        let main = Symbol.allCases.compactMap { opt.symbols[$0] }.joined(separator: ","), start = nowNs() - Int64(opt.backfillHours * 3600) * nsPerSec
        func sub(_ schema: String, _ syms: String, snapshot: Bool = false, start: Int64? = nil) {
            send(c, "schema=\(schema)|stype_in=continuous|symbols=\(syms)|snapshot=\(snapshot ? 1 : 0)|is_last=1\(start.map { "|start=\($0)" } ?? "")\n")
        }
        sub("trades", main, start: start)
        sub("statistics", main, start: start)
        if opt.mbo { sub("mbo", main, snapshot: true) }
        if !opt.related.isEmpty { sub("ohlcv-1m", opt.related.joined(separator: ","), start: nowNs() - 3 * 3600 * nsPerSec) }
        send(c, "start_session\n")
    }

    private func binary(_ d: Data, _ gen: Int) {
        decoder.feed(d)
        let n = nowNs()
        var out: [Symbol: [MarketEvent]] = [:]
        var fatal: String?
        do {
            try decoder.drain { id, r in
                switch r {
                case .mapping(let input, let output):
                    if let s = opt.symbols.first(where: { $0.value == input })?.key {
                        inst[id] = s
                        sink?.source(s, SourceInfo(provider: "Databento", contract: output, kind: .live, hasMBO: opt.mbo))
                    } else if opt.related.contains(input) { relatedInst[id] = output }
                case .ohlcv(let close, let ts):
                    if let name = relatedInst[id], close != DBNDecoder.undefPrice { sink?.related(name, Double(close) / 1e9, ts) }
                case .error(let m): fatal = m
                case .system:
                    for s in Symbol.allCases { out[s, default: []].append(MarketEvent(ts: 0, recv: n, kind: .heartbeat)) }
                default:
                    guard let s = inst[id], let e = conv[s]!.convert(r, received: n) else { return }
                    if case .trade = e.kind {
                        lastTradeRecv[s] = n
                        if backfilling[s] == true, n - e.ts < 5 * nsPerSec { backfilling[s] = false; out[s, default: []].append(MarketEvent(ts: e.ts, recv: n, kind: .backfill(false))) }
                    }
                    out[s, default: []].append(e)
                }
            }
        } catch { return retry(error.localizedDescription, gen) }
        for (s, e) in out { sink?.events(s, e) }
        if let f = fatal { retry(f, gen) }
    }
}
