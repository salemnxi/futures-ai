import Foundation

/// Optional qualitative reading of a scenario. Claude receives derived values as JSON and may only explain them.
/// The numbers on screen never come from here, and the app works the same without it.
public final class ClaudeClient {
    public static let model = "claude-opus-5-6"
    public enum Failure: Error, LocalizedError {
        case http(Int), refused, badOutput(String)
        public var errorDescription: String? {
            switch self { case .http(let c): return "Claude API أعاد الرمز \(c)"; case .refused: return "لم يقدم Claude تفسيراً"; case .badOutput(let s): return "رُفض رد Claude: \(s)" }
        }
    }
    private let key: String, url: URL, session: URLSession
    public init(key: String, url: URL = URL(string: "https://api.anthropic.com/v1/messages")!) {
        self.key = key; self.url = url
        let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 60; session = URLSession(configuration: c)
    }

    /// Only derived values: no ticks, no order book, no trade list.
    public static func payload(_ s: MarketSnapshot) -> [String: Any] {
        var p: [String: Any] = ["instrument": s.symbol.rawValue, "data_kind": s.source?.kind.rawValue ?? "none", "market_state": s.context.marketState,
                                "trend_15m": s.context.trend15, "trend_60m": s.context.trend60]
        p["pressure"] = s.pressure.compactMap { w in w.buyShare.map { ["minutes": w.minutes, "buy_pct": Int(($0 * 100).rounded()), "sell_pct": 100 - Int(($0 * 100).rounded())] } }
        if let c = s.scenario {
            p["scenario"] = ["model": c.strategy.nameAr, "direction": c.direction.nameAr, "status": c.status.nameAr, "entry": [c.entryLow, c.entryHigh], "invalidation": c.invalidation,
                             "targets": c.targets.map { ["price": $0.price, "basis": $0.basis] as [String: Any] },
                             "evidence": c.evidence.map { ["name": $0.name, "met": $0.met] as [String: Any] }, "news": c.newsWarning ?? "none"] as [String: Any]
        }
        return p
    }
    static let system = """
    You explain a futures market scenario to its reader in Arabic. The JSON holds values that a local engine computed. \
    Write one or two short sentences: what supports the scenario, and what weakens it. Use only facts and numbers in the JSON, \
    write digits as 0-9, and do not add prices, probabilities, success rates or advice to trade. If data_kind is simulated, say it is a simulation.
    """
    func request(_ payload: [String: Any]) throws -> URLRequest {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        let schema: [String: Any] = ["type": "object", "properties": ["summary": ["type": "string"]], "required": ["summary"], "additionalProperties": false]
        let body: [String: Any] = ["model": Self.model, "max_tokens": 4000, "system": Self.system, "fallbacks": "default",
                                   "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema] as [String: Any]] as [String: Any],
                                   "messages": [["role": "user", "content": json]]]
        var r = URLRequest(url: url); r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type"); r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version"); r.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }
    public func explain(_ s: MarketSnapshot) async throws -> String {
        let p = Self.payload(s)
        let (d, resp) = try await session.data(for: request(p))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.http(code) }
        return try Self.parse(d, payload: p)
    }
    static func parse(_ d: Data, payload: [String: Any]) throws -> String {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw Failure.badOutput("صيغة غير متوقعة") }
        guard o["stop_reason"] as? String == "end_turn" else { throw Failure.refused }
        let text = (o["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard let j = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], let s = j["summary"] as? String, !s.isEmpty, s.count < 800 else { throw Failure.badOutput("صيغة غير متوقعة") }
        if let bad = unknownNumber(s, payload: payload) { throw Failure.badOutput("رقم غير موجود في البيانات: \(bad)") }
        return s
    }
    /// First number in the text that is not in the data that was sent.
    static func unknownNumber(_ text: String, payload: [String: Any]) -> String? {
        var known = Set<Double>()
        func walk(_ v: Any) {
            if let a = v as? [Any] { a.forEach(walk) } else if let m = v as? [String: Any] { m.values.forEach(walk) }
            else if let s = v as? String { numbers(s).forEach { known.insert($0.1) } } else if let n = v as? NSNumber { known.insert(abs(n.doubleValue)) }
        }
        walk(payload); known.formUnion([15, 60, 1])
        return numbers(text).first { n in !known.contains { abs($0 - n.1) < 1e-6 } }?.0
    }
    static func numbers(_ s: String) -> [(String, Double)] {
        let t = String(s.map { c in c.wholeNumberValue.flatMap { $0 < 10 && !c.isASCII ? Character(String($0)) : nil } ?? (c == "٫" ? "." : c == "٬" ? "," : c) })
        let rx = try! NSRegularExpression(pattern: #"\d[\d,]*(?:\.\d+)?"#)
        return rx.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { m in
            let x = String(t[Range(m.range, in: t)!]); return Double(x.replacingOccurrences(of: ",", with: "")).map { (x, $0) } }
    }
}
