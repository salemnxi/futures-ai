import Foundation
import Network
import Security

/// Local WebSocket endpoint for the Bookmap and ATAS add-ons. Listens on 127.0.0.1 only and needs a token.
/// It accepts market data messages and nothing else; there is no message that could reach a trading platform.
///
/// Client messages (JSON text frames):
///   {"type":"hello","token":"…","source":"Bookmap","symbol":"GC","contract":"GCG7","tick":0.1,"delayed":false,"mbo":true}
///   {"type":"batch","seq":12,"events":[["t",ts,price,size,"B"],["o",ts,"A",id,"B",price,size],["f",ts,id,price,size],["d",ts,"A",price,size],["r",ts],["s",ts],["h",ts]]}
/// ts = exchange time in ns UTC. t: trade with aggressor B/S/N. o: order Add/Modify/Cancel. d: absolute level size. r: clear book. s: snapshot complete. h: heartbeat.
public final class BridgeServer: MarketFeed {
    public static let defaultPort: UInt16 = 47831
    private let port: UInt16
    private let token: String
    private let q = DispatchQueue(label: "bridge", qos: .userInitiated)
    private var listener: NWListener?
    private var sink: FeedSink?
    private final class Client { var conn: NWConnection; var symbol: Symbol?; var seq: Int64 = -1; var rejected = 0; var snapshotDone = false; init(_ c: NWConnection) { conn = c } }
    private var clients: [ObjectIdentifier: Client] = [:]
    public var onLog: ((String) -> Void)?

    public init(port: UInt16 = BridgeServer.defaultPort, token: String) { self.port = port; self.token = token }

    /// Random per-installation token. The add-ons read it from a file only this macOS user can open.
    public static func loadToken() throws -> String {
        try AppPaths.ensure()
        if let t = try? String(contentsOf: AppPaths.bridgeToken, encoding: .utf8), t.count == 64 { return t }
        var b = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &b) == errSecSuccess else { throw NSError(domain: "Bridge", code: 1) }
        let t = b.map { String(format: "%02x", $0) }.joined()
        FileManager.default.createFile(atPath: AppPaths.bridgeToken.path, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600])
        return t
    }
    public func start(_ sink: FeedSink) {
        q.async { [self] in
            self.sink = sink
            let ws = NWProtocolWebSocket.Options(); ws.autoReplyPing = true; ws.maximumMessageSize = 8 << 20
            // Browsers always send Origin. No add-on does, so a web page cannot use this port.
            ws.setClientRequestHandler(q) { _, headers in
                let web = headers.contains { $0.name.lowercased() == "origin" }
                return NWProtocolWebSocket.Response(status: web ? .reject : .accept, subprotocol: nil)
            }
            let p = NWParameters.tcp
            p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!)
            p.allowLocalEndpointReuse = true
            do {
                let l = try NWListener(using: p)
                l.stateUpdateHandler = { [weak self] s in
                    switch s {
                    case .ready: self?.sink?.state(.reconnecting("بانتظار الإضافة"))
                    case .failed(let e): self?.sink?.state(.failed(e.localizedDescription))
                    default: break
                    }
                }
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                l.start(queue: q); listener = l
            } catch { sink.state(.failed(error.localizedDescription)) }
        }
    }
    public func stop() { q.sync { listener?.cancel(); listener = nil; clients.values.forEach { $0.conn.cancel() }; clients = [:]; sink = nil } }

    private func accept(_ c: NWConnection) {
        guard clients.count < 8 else { c.cancel(); return }
        let cl = Client(c); clients[ObjectIdentifier(cl)] = cl
        c.stateUpdateHandler = { [weak self, weak cl] s in
            guard let self, let cl else { return }
            switch s { case .failed, .cancelled: self.drop(cl); default: break }
        }
        c.start(queue: q); receive(cl)
        q.asyncAfter(deadline: .now() + 5) { [weak self, weak cl] in if let cl, cl.symbol == nil { self?.drop(cl) } }
    }
    private func drop(_ cl: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(cl)) != nil else { return }
        cl.conn.cancel()
        if let s = cl.symbol { let n = nowNs(); sink?.events(s, [MarketEvent(ts: n, recv: 0, kind: .gap("انفصلت الإضافة"))]) }
        if !clients.values.contains(where: { $0.symbol != nil }) { sink?.state(.reconnecting("بانتظار الإضافة")) }
    }
    private func receive(_ cl: Client) {
        cl.conn.receiveMessage { [weak self, weak cl] d, _, _, err in
            guard let self, let cl, self.clients[ObjectIdentifier(cl)] != nil else { return }
            if err != nil { return self.drop(cl) }
            guard let d, !d.isEmpty else { return self.drop(cl) }
            if self.handle(d, cl) { self.receive(cl) } else { self.drop(cl) }
        }
    }
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8); guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    private func handle(_ d: Data, _ cl: Client) -> Bool {
        guard let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let type = m["type"] as? String else { return false }
        if cl.symbol == nil {
            guard type == "hello", let t = m["token"] as? String, Self.same(t, token) else { onLog?("الجسر: رُفض اتصال دون رمز صحيح"); return false }
            guard let s = Symbol(rawValue: m["symbol"] as? String ?? ""), let tick = m["tick"] as? Double, abs(tick - s.tickSize) < 1e-9 else { onLog?("الجسر: الرمز أو حجم التك غير متطابق"); return false }
            guard !clients.values.contains(where: { $0.symbol == s }) else { onLog?("الجسر: يوجد مصدر آخر للأداة نفسها"); return false }
            cl.symbol = s
            sink?.source(s, SourceInfo(provider: String((m["source"] as? String ?? "إضافة").prefix(40)), contract: String((m["contract"] as? String ?? "غير محدد").prefix(40)),
                                       kind: m["delayed"] as? Bool == true ? .delayed : .live, hasMBO: m["mbo"] as? Bool ?? false))
            sink?.events(s, [MarketEvent(ts: 0, recv: nowNs(), kind: .clearBook)])
            sink?.state(.connected)
            return true
        }
        guard type == "batch", let s = cl.symbol, let ev = m["events"] as? [[Any]] else { return false }
        let n = nowNs()
        var out: [MarketEvent] = []; out.reserveCapacity(ev.count)
        if let q = (m["seq"] as? NSNumber)?.int64Value {
            if cl.seq >= 0, q != cl.seq + 1 { out.append(MarketEvent(ts: n, recv: n, kind: .gap("قفز التسلسل من \(cl.seq) إلى \(q)"))) }
            cl.seq = q
        }
        for e in ev { if let x = Self.parse(e, s, n, snapshot: !cl.snapshotDone) { out.append(x); if x.snapshot && x.last { cl.snapshotDone = true } } else { cl.rejected += 1 } }
        if cl.rejected > 0, cl.rejected % 100 == 1 { onLog?("الجسر: رسائل مرفوضة \(cl.rejected)") }
        sink?.events(s, out)
        return true
    }
    static func orderID(_ v: Any) -> UInt64? {
        if let n = v as? NSNumber { return n.uint64Value }
        guard let s = v as? String, !s.isEmpty else { return nil }
        if let n = UInt64(s) { return n }
        return s.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }
    static func parse(_ e: [Any], _ s: Symbol, _ recv: Int64, snapshot: Bool) -> MarketEvent? {
        guard e.count >= 2, let k = e[0] as? String, let ts = (e[1] as? NSNumber)?.int64Value, ts > 0, ts < recv + 60 * nsPerSec else { return nil }
        func px(_ i: Int) -> Int? { i < e.count ? (e[i] as? NSNumber).flatMap { s.exactTicks($0.doubleValue) } : nil }
        func sz(_ i: Int) -> Int? { i < e.count ? (e[i] as? NSNumber).map(\.intValue).flatMap { $0 >= 0 && $0 < 10_000_000 ? $0 : nil } : nil }
        func side(_ i: Int) -> Side? { i < e.count ? (e[i] as? String).flatMap(Side.init(rawValue:)) : nil }
        func ev(_ x: EventKind, last: Bool = true, snap: Bool = false) -> MarketEvent { MarketEvent(ts: ts, recv: recv, kind: x, last: last, snapshot: snap) }
        switch k {
        case "t":
            guard let p = px(2), let z = sz(3), z > 0, let a = e.count > 4 ? e[4] as? String : nil else { return nil }
            return ev(.trade(price: p, size: z, aggressor: a == "B" ? .buy : a == "S" ? .sell : .unknown))
        case "o":
            guard e.count >= 7, let a = (e[2] as? String).flatMap(OrderAction.init(rawValue:)), let id = orderID(e[3]), let sd = side(4), let p = px(5), let z = sz(6) else { return nil }
            return ev(.order(a, id: id, side: sd, price: p, size: z), last: !snapshot, snap: snapshot)
        case "f":
            guard e.count >= 5, let id = orderID(e[2]), let p = px(3), let z = sz(4) else { return nil }
            return ev(.fill(id: id, price: p, size: z))
        case "d":
            guard let sd = side(2), let p = px(3), let z = sz(4) else { return nil }
            return ev(.level(side: sd, price: p, size: z), last: !snapshot, snap: snapshot)
        case "r": return ev(.clearBook)
        case "s": return ev(.heartbeat, last: true, snap: true)
        case "h": return ev(.heartbeat)
        default: return nil
        }
    }
}
