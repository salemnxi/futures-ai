import XCTest
import Network
import CryptoKit
@testable import SFCore

/// Builds DBN bytes the way Databento documents them, so the decoder is tested without their service.
enum DBNBytes {
    static func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }
    static func hd(_ rtype: UInt8, _ size: Int, _ inst: UInt32, _ ts: Int64) -> [UInt8] { [UInt8(size / 4), rtype] + le(UInt16(1)) + le(inst) + le(UInt64(ts)) }
    static let meta: [UInt8] = Array("DBN".utf8) + [3] + le(UInt32(12)) + [UInt8](repeating: 0, count: 12)
    static func trade(_ inst: UInt32, _ px: Double, _ z: UInt32, _ side: String, _ ts: Int64) -> [UInt8] {
        hd(0, 48, inst, ts) + le(Int64((px * 1e9).rounded())) + le(z) + [UInt8(ascii: "T"), side.utf8.first!, 0x80, 0] + le(UInt64(ts + 1000)) + le(Int32(0)) + le(UInt32(1))
    }
    static func mbo(_ inst: UInt32, _ act: String, _ side: String, _ id: UInt64, _ px: Double, _ z: UInt32, _ flags: UInt8, _ ts: Int64) -> [UInt8] {
        hd(0xA0, 56, inst, ts) + le(id) + le(Int64((px * 1e9).rounded())) + le(z) + [flags, 0, act.utf8.first!, side.utf8.first!] + le(UInt64(ts + 1000)) + le(Int32(0)) + le(UInt32(1))
    }
    static func pad(_ s: String, _ n: Int) -> [UInt8] { Array(s.utf8) + [UInt8](repeating: 0, count: n - s.utf8.count) }
    static func map(_ inst: UInt32, _ a: String, _ b: String) -> [UInt8] { hd(0x16, 176, inst, 0) + [0] + pad(a, 71) + [0] + pad(b, 71) + le(UInt64(0)) + le(UInt64(0)) }
    static func settle(_ inst: UInt32, _ px: Double) -> [UInt8] { hd(0x18, 80, inst, 1) + le(UInt64(1)) + le(UInt64(1)) + le(Int64(px * 1e9)) + le(Int64(0)) + le(UInt32(0)) + le(Int32(0)) + le(UInt16(3)) + le(UInt16(0)) + [1, 0] + [UInt8](repeating: 0, count: 18) }
}

final class DBNTests: XCTestCase {
    func testDecodeInSmallChunks() throws {
        let all = DBNBytes.meta + DBNBytes.trade(5, 1234.5, 3, "B", 10) + DBNBytes.mbo(5, "A", "A", 77, 1235.0, 4, 0xA0, 11) + DBNBytes.map(5, "GC.v.0", "GCG7") + DBNBytes.settle(5, 1200) + DBNBytes.trade(5, 1234.55, 1, "A", 12) + DBNBytes.trade(5, 1234.4, 1, "N", 13)
        var d = DBNDecoder(), c = DBNConverter(symbol: .GC, tradesFromMBO: false), ev: [MarketEvent] = [], maps: [String] = []
        for i in stride(from: 0, to: all.count, by: 7) { d.feed(Data(all[i..<min(i + 7, all.count)])); try d.drain { _, r in if case .mapping(let a, let b) = r { maps.append(a + ">" + b) }; if let e = c.convert(r, received: nil) { ev.append(e) } } }
        XCTAssertEqual(maps, ["GC.v.0>GCG7"]); XCTAssertEqual(ev.count, 4); XCTAssertEqual(c.rejected, 1, "off-tick price is rejected, not rounded")
        if case .trade(let p, let z, let a) = ev[0].kind { XCTAssertEqual(p, 12345); XCTAssertEqual(z, 3); XCTAssertEqual(a, .buy) } else { XCTFail() }
        if case .order(.add, 77, .ask, 12350, 4) = ev[1].kind { XCTAssertTrue(ev[1].snapshot && ev[1].last) } else { XCTFail() }
        if case .settlement(12000) = ev[2].kind {} else { XCTFail() }
        if case .trade(_, _, .unknown) = ev[3].kind {} else { XCTFail("unknown side stays unknown") }
    }
    func testRejectsOtherFiles() { var d = DBNDecoder(); d.feed(Data([0x28, 0xB5, 0x2F, 0xFD, 0, 0, 0, 0])); XCTAssertThrowsError(try d.drain { _, _ in }) }
}

/// Stand-in for the Databento gateway: same handshake, on loopback.
final class MockGateway {
    let l: NWListener, q = DispatchQueue(label: "gw"); var subs: [String] = [], conns = 0, ok = true; let key: String; var payload: [UInt8]; var closeAfter = false
    var live: [NWConnection] = []
    init(key: String, payload: [UInt8]) throws { self.key = key; self.payload = payload; let p = NWParameters.tcp; p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any); l = try NWListener(using: p) }
    func start() -> UInt16 {
        let up = DispatchSemaphore(value: 0); l.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        l.newConnectionHandler = { [self] c in conns += 1; live.append(c); c.start(queue: q); c.send(content: Data("lsg_version=0.5\ncram=abc123\n".utf8), completion: .idempotent); read(c, Data()) }
        l.start(queue: q); up.wait(); return l.port!.rawValue
    }
    func read(_ c: NWConnection, _ b: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] d, _, done, _ in
            guard let d, !done else { return }
            var b = b + d
            while let i = b.firstIndex(of: 10) {
                let s = String(decoding: b[b.startIndex..<i], as: UTF8.self); b = Data(b[(i + 1)...])
                if s.hasPrefix("auth=") {
                    let want = SHA256.hash(data: Data("abc123|\(key)".utf8)).map { String(format: "%02x", $0) }.joined() + "-" + key.suffix(5)
                    let good = s.hasPrefix("auth=\(want)|dataset=GLBX.MDP3|encoding=dbn|"); c.send(content: Data((good ? "success=1|session_id=9\n" : "success=0|error=Authentication failed.\n").utf8), completion: .idempotent)
                } else if s.hasPrefix("start_session") { c.send(content: Data(payload), completion: .contentProcessed { [self] _ in if closeAfter { closeAfter = false; c.cancel() } }) } else { subs.append(s) }
            }
            read(c, b)
        }
    }
}

final class FeedTests: XCTestCase {
    let key = "db-TESTKEYTESTKEYTESTKEYTESTKE12"
    func opts(_ p: UInt16) -> DatabentoFeed.Options { var o = DatabentoFeed.Options(); o.host = "127.0.0.1"; o.port = p; return o }

    func testSessionAndReconnect() throws {
        let n = nowNs()
        let g = try MockGateway(key: key, payload: DBNBytes.meta + DBNBytes.map(5, "GC.v.0", "GCG7") + DBNBytes.mbo(5, "A", "B", 1, 1000, 5, 0xA0, n) + DBNBytes.trade(5, 1000.1, 2, "B", n)); g.closeAfter = true
        let f = DatabentoFeed(key: key, options: opts(g.start())), lock = NSLock()
        var trades = 0, gaps = 0, back: [Bool] = [], src: SourceInfo?, states: [FeedState] = []
        let twice = expectation(description: "trade after reconnect"); twice.assertForOverFulfill = false
        f.start(FeedSink(events: { s, ev in lock.lock(); defer { lock.unlock() }
            for e in ev where s == .GC { switch e.kind { case .trade(let p, _, _): XCTAssertEqual(p, 10001); trades += 1; if trades == 2 { twice.fulfill() }; case .gap: gaps += 1; case .backfill(let b): back.append(b); default: break } } },
            state: { s in lock.lock(); states.append(s); lock.unlock() }, source: { s, i in if s == .GC { src = i } }, related: { _, _, _ in }))
        wait(for: [twice], timeout: 15); f.stop()
        XCTAssertEqual(src?.contract, "GCG7"); XCTAssertEqual(src?.kind, .live); XCTAssertGreaterThanOrEqual(gaps, 1); XCTAssertEqual(back.prefix(3), [true, false, true]); XCTAssertEqual(g.conns, 2)
        XCTAssertTrue(states.contains(.connected)); XCTAssertTrue(g.subs.contains { $0.hasPrefix("schema=mbo|stype_in=continuous|symbols=GC.v.0,NQ.v.0|snapshot=1") }); XCTAssertTrue(g.subs.contains { $0.hasPrefix("schema=trades") && $0.contains("|start=") })
        XCTAssertFalse(g.subs.joined().contains(key))
    }
    func testBadKeyStops() throws {
        let g = try MockGateway(key: "db-OTHERKEYOTHERKEYOTHERKEYOTHER", payload: []), f = DatabentoFeed(key: key, options: opts(g.start()))
        let e = expectation(description: "failed"); f.start(FeedSink(events: { _, _ in }, state: { if case .failed(let m) = $0 { XCTAssertTrue(m.contains("Authentication")); e.fulfill() } }, source: { _, _ in }, related: { _, _, _ in }))
        wait(for: [e], timeout: 5); Thread.sleep(forTimeInterval: 2.5); XCTAssertEqual(g.conns, 1, "a rejected key is not retried"); f.stop()
    }
}

final class BridgeTests: XCTestCase {
    /// Test processes run side by side, so each starts at its own port.
    static var port = UInt16.random(in: 40000...47000)
    let token = String(repeating: "ab", count: 32)
    func send(_ t: URLSessionWebSocketTask, _ s: String) { let e = expectation(description: "sent"); t.send(.string(s)) { _ in e.fulfill() }; wait(for: [e], timeout: 5) }
    func make(_ got: @escaping ([MarketEvent]) -> Void, _ src: @escaping (SourceInfo) -> Void = { _ in }) -> (BridgeServer, URL) {
        Self.port += 1; let b = BridgeServer(port: Self.port, token: token)
        b.start(FeedSink(events: { _, e in got(e) }, state: { _ in }, source: { _, i in src(i) }, related: { _, _, _ in })); Thread.sleep(forTimeInterval: 0.3)
        return (b, URL(string: "ws://127.0.0.1:\(Self.port)/")!)
    }
    func testAddOnSession() {
        let done = expectation(description: "events"); var all: [MarketEvent] = [], info: SourceInfo?; done.assertForOverFulfill = false
        let (b, u) = make({ all += $0; if all.contains(where: { if case .gap = $0.kind { return true }; return false }) { done.fulfill() } }, { info = $0 })
        let t = URLSession.shared.webSocketTask(with: u); t.resume(); let n = nowNs()
        send(t, #"{"type":"hello","token":"\#(token)","source":"Bookmap","symbol":"GC","contract":"GCG7","tick":0.1,"delayed":false,"mbo":true}"#)
        send(t, #"{"type":"batch","seq":0,"events":[["o",\#(n),"A","8123456789012","B",1000.1,5],["s",\#(n)],["t",\#(n),1000.1,2,"S"],["t",\#(n),1000.13,2,"S"],["t",\#(n),1000.2,-4,"B"],["x",1]]}"#)
        send(t, #"{"type":"batch","seq":2,"events":[["h",\#(n)]]}"#)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(info, SourceInfo(provider: "Bookmap", contract: "GCG7", kind: .live, hasMBO: true))
        let trades = all.compactMap { e -> (Int, Int, Aggressor)? in if case .trade(let p, let z, let a) = e.kind { return (p, z, a) }; return nil }
        XCTAssertEqual(trades.count, 1, "off-tick and negative sizes are rejected"); XCTAssertEqual(trades[0].0, 10001); XCTAssertEqual(trades[0].2, .sell)
        t.cancel(); b.stop()
    }
    func testRejectsWrongTokenAndBrowsers() {
        var count = 0; let (b, u) = make({ count += $0.count })
        let t = URLSession.shared.webSocketTask(with: u); t.resume(); send(t, #"{"type":"hello","token":"nope","symbol":"GC","tick":0.1}"#)
        let c = expectation(description: "closed"); t.receive { if case .failure = $0 { c.fulfill() } }; wait(for: [c], timeout: 5)
        // Raw handshakes: the same request with and without Origin, so the header alone decides.
        func shake(_ origin: String) -> String {
            let k = NWConnection(host: "127.0.0.1", port: .init(rawValue: Self.port)!, using: .tcp), e = expectation(description: "answer"); var got = ""; k.start(queue: .global())
            k.send(content: Data("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\(origin)\r\n".utf8), completion: .idempotent)
            k.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, done, err in got = d.map { String(decoding: $0, as: UTF8.self) } ?? "none done=\(done) \(String(describing: err))"; e.fulfill() }
            wait(for: [e], timeout: 5); k.cancel(); return got
        }
        let plain = shake(""); XCTAssertTrue(plain.contains(" 101 "), plain.debugDescription); let web = shake("Origin: https://evil.example\r\n"); XCTAssertFalse(web.contains(" 101 "), web)
        XCTAssertEqual(count, 0); b.stop()
    }
}

final class ServiceTests: XCTestCase {
    func testStoreAndSessionRestore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let s = try Store(url: dir.appendingPathComponent("a.sqlite"))
        s.log("info", "x", "key db-ABCDEF123456 token=abcdefgh"); s.flush(); XCTAssertFalse(s.logs()[0].message.contains("ABCDEF")); XCTAssertFalse(s.logs()[0].message.contains("abcdefgh"))
        let r = SessionEngine.Range(id: "day", start: T0, end: T0 + 23 * 3600 * nsPerSec, high: 10, low: 5, complete: true); s.save([r], contract: "GCG7", ts: T0 + 3600 * nsPerSec); s.flush()
        XCTAssertTrue(s.sessions(contract: "GCJ7", before: T0 + 7200 * nsPerSec).isEmpty, "another expiry is never compared")
        XCTAssertTrue(s.sessions(contract: "GCG7", before: T0 + 3660 * nsPerSec)[0].complete); XCTAssertFalse(s.sessions(contract: "GCG7", before: T0 + 7200 * nsPerSec)[0].complete, "an hour was missed")
        let e = SessionEngine(); e.restore([SessionEngine.Range(id: "day", start: ns("2026-12-15T23:00:00Z"), end: ns("2026-12-16T22:00:00Z"), high: 120, low: 80, complete: true)])
        _ = e.trade(ts: T0, price: 100, tolerance: 3); XCTAssertEqual(e.ranges["day"]!.count, 1); XCTAssertEqual(e.ranges["day"]![0].high, 120)
    }
    func testKeychainRoundTrip() {
        let svc = "com.futures-ai.app.tests"; XCTAssertTrue(Keychain.set("value-1", "k", service: svc)); XCTAssertTrue(Keychain.has("k", service: svc)); XCTAssertEqual(Keychain.get("k", service: svc), "value-1")
        XCTAssertTrue(Keychain.set("", "k", service: svc)); XCTAssertFalse(Keychain.has("k", service: svc))
    }
    func testAlertGate() {
        let g = AlertGate(); func a(_ k: AlertKind, _ key: String, _ s: Int64) -> AlertEvent { AlertEvent(kind: k, key: key, title: "", body: "", ts: T0 + s * nsPerSec, symbol: nil) }
        XCTAssertTrue(g.allow(a(.liquidityNear, "x", 0))); XCTAssertFalse(g.allow(a(.liquidityNear, "x", 60))); XCTAssertTrue(g.allow(a(.liquidityNear, "x", 1801)))
        let h = AlertGate(); XCTAssertEqual((0..<10).filter { h.allow(a(.sessionBreak, "\($0)", Int64($0))) }.count, 4); XCTAssertTrue(h.allow(a(.dataLoss, "d", 11)))
        XCTAssertFalse(AlertGate(enabled: []).allow(a(.dataLoss, "d", 0)))
    }
    func testNewsMessages() {
        let c = FinancialJuiceClient(key: "k", channel: .both); var items: [NewsItem] = [], br: [NewsItem] = []; c.onItems = { items = $0 }; c.onBreaking = { br.append($0) }
        let t = ISO8601DateFormatter().string(from: Date().addingTimeInterval(600))
        func cal(_ act: String) -> Data { Data(#"{"seq":5,"type":"calendar","event":"changed","data":{"id":7,"title":"US CPI","country":"US","timeUtc":"\#(t)","impact":1,"actual":\#(act),"forecast":"3%","previous":"3.1%"}}"#.utf8) }
        c.message(cal("null")); XCTAssertEqual(items.first?.title, "US CPI"); XCTAssertNil(items.first?.actual); XCTAssertTrue(br.isEmpty)
        c.message(cal(#""2.9%""#)); XCTAssertEqual(br.first?.actual, "2.9%"); c.message(Data(#"{"seq":6,"type":"calendar","event":"deleted","data":{"id":7}}"#.utf8)); XCTAssertTrue(items.isEmpty)
    }
    func testClaudeCannotIntroduceNumbers() throws {
        let p: [String: Any] = ["entry": [2345.6, 2346.1], "buy_pct": 61]
        func body(_ s: String, _ stop: String = "end_turn") -> Data { let t = String(decoding: try! JSONSerialization.data(withJSONObject: ["summary": s]), as: UTF8.self); return try! JSONSerialization.data(withJSONObject: ["stop_reason": stop, "content": [["type": "text", "text": t]]]) }
        XCTAssertNoThrow(try ClaudeClient.parse(body("الضغط الشرائي 61% قرب 2,345.6"), payload: p)); XCTAssertThrowsError(try ClaudeClient.parse(body("الهدف 2360"), payload: p)); XCTAssertThrowsError(try ClaudeClient.parse(body("احتمال ٨٠٪"), payload: p)); XCTAssertThrowsError(try ClaudeClient.parse(body("نص", "refusal"), payload: p))
    }
    func testClaudePayloadHasNoRawBook() { let e = MarketEngine(symbol: .GC); let k = Set(ClaudeClient.payload(e.snapshot()).keys); XCTAssertTrue(k.isSubset(of: ["instrument", "data_kind", "market_state", "trend_15m", "trend_60m", "pressure", "scenario"])) }
    func testLevelImport() throws { XCTAssertEqual(try LevelImport.parse("instrument,name,price\nNDX,Call Wall,25000\nQQQ,Zero Gamma,600.5").count, 2); XCTAssertThrowsError(try LevelImport.parse("NDX,Call Wall,abc")) }
    func testCorrelation() {
        let i = IntermarketEngine(); var g = SplitMix(1), bars: [Bar] = [], c = 1000.0, m: Int64 = T0 - T0 % (60 * nsPerSec)
        for _ in 0..<100 { c += g.gauss() * 5; let p = Int(c.rounded()); bars.append(Bar(start: m, open: p, high: p, low: p, close: p)); i.add("X", close: 5000 - Double(p), minute: m); m += 60 * nsPerSec }
        XCTAssertLessThan(i.snapshot(against: bars)[0].correlation!, -0.95); XCTAssertNil(i.snapshot(against: Array(bars.suffix(30)))[0].correlation)
    }
}
