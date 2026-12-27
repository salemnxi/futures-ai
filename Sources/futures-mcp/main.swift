import Foundation
import SFCore

// Read-only MCP server over stdio. It reads files the app writes; it opens no port, holds no key and has no tool that changes anything.
setvbuf(stdout, nil, _IONBF, 0)

func toolDefs() -> [[String: Any]] {
    let sym: [String: Any] = ["type": "object", "properties": ["symbol": ["type": "string", "enum": ["GC", "NQ"], "description": "Instrument. Omit for both."]], "additionalProperties": false]
    let none: [String: Any] = ["type": "object", "properties": [String: Any](), "additionalProperties": false]
    func t(_ n: String, _ d: String, _ s: [String: Any]) -> [String: Any] { ["name": n, "description": d, "inputSchema": s, "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false]] }
    return [
        t("get_market_state", "Current price, change, data quality, buy/sell pressure, volatility and trend context. Check mode: 'simulated' values are not market prices; in 'free_reference' mode the quotes are spot gold and the QQQ fund, not futures.", sym),
        t("get_liquidity", "Three strongest visible resting sell and buy levels, with observed contracts, distance and state.", sym),
        t("get_sessions", "Session highs and lows (Asia, London, New York, full day, previous day, weeks).", sym),
        t("get_scenarios", "Current scenario per instrument, with evidence, invalidation and targets.", sym),
        t("get_scenario_history", "Last recorded scenarios for the active mode.", none),
        t("get_backtest_results", "Back test reports. Performance numbers are withheld unless they come from historical data with a sufficient test sample.", none),
        t("get_provenance", "Source, formula and event time of each displayed value.", sym),
    ]
}
struct ToolError: Error { var m: String }
func state() throws -> StateFile {
    guard let d = try? Data(contentsOf: AppPaths.state), let s = try? JSONDecoder().decode(StateFile.self, from: d) else { throw ToolError(m: "No state yet. Open Futures AI first.") }
    return s
}
func enc<T: Encodable>(_ v: T) -> Any { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(v), options: .fragmentsAllowed)) ?? NSNull() }

func call(_ name: String, _ a: [String: Any]) throws -> Any {
    if name == "get_backtest_results" {
        return Backtester.loadAll().prefix(20).map { r -> Any in
            if r.displayable { return enc(r) }
            return ["id": r.id, "symbol": r.symbol.rawValue, "kind": r.kind.rawValue, "test_trades": r.trades, "withheld": "Not shown: simulated data or test sample below \(StatisticalValidation.minSample).", "notes": r.notes] as [String: Any]
        }
    }
    let s = try state(), age = Double(nowNs() - s.generatedAt) / 1e9
    if name == "get_scenario_history" {
        let st = try Store(url: AppPaths.root.appendingPathComponent(s.mode == "simulated" ? "demo.sqlite" : "live.sqlite"))
        return ["mode": s.mode, "scenarios": st.scenarios(50).map { enc($0) }] as [String: Any]
    }
    let m = s.markets.filter { a["symbol"] == nil || $0.symbol.rawValue == a["symbol"] as? String }
    let body: [Any] = try m.map { x in
        var o: [String: Any] = ["symbol": x.symbol.rawValue, "source": enc(x.source), "quality": enc(x.quality), "dubai_time": Fmt.dateTime(x.generatedAt)]
        switch name {
        case "get_market_state": o["price"] = x.price ?? NSNull(); o["change_pct"] = x.changePct ?? NSNull(); o["pressure"] = enc(x.pressure); o["context"] = enc(x.context); o["profile"] = enc(x.profile); o["flow"] = enc(x.flow)
        case "get_liquidity": o["book_pressure"] = enc(x.bookPressure); o["sell"] = enc(x.sellLiquidity); o["buy"] = enc(x.buyLiquidity); o["coverage"] = x.bookCoverage ?? NSNull()
        case "get_sessions": o["sessions"] = enc(x.sessions); o["weeks"] = enc(x.extendedSessions)
        case "get_scenarios": o["scenario"] = enc(x.scenario); o["entry_zones"] = enc(x.zones)
        case "get_provenance": o["values"] = enc(x.provenance)
        default: throw ToolError(m: "Unknown tool \(name)")
        }
        return o
    }
    return ["mode": s.mode, "feed": s.feed, "age_seconds": (age * 10).rounded() / 10, "stale": age > 5, "markets": body, "free_reference_quotes": name == "get_market_state" ? enc(s.freeQuotes) : NSNull(), "upcoming_events": name == "get_market_state" ? enc(Array(s.news.filter { $0.isCalendar && $0.time > nowNs() }.prefix(8))) : NSNull()] as [String: Any]
}

func reply(_ id: Any, _ k: String, _ v: Any) {
    guard var d = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, k: v], options: [.withoutEscapingSlashes]) else { return }
    d.append(10); FileHandle.standardOutput.write(d)
}
while let line = readLine() {
    guard !line.isEmpty else { continue }
    guard let m = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { reply(NSNull(), "error", ["code": -32700, "message": "Parse error"]); continue }
    guard let id = m["id"], let method = m["method"] as? String else { continue } // notifications need no answer
    let p = m["params"] as? [String: Any] ?? [:]
    switch method {
    case "initialize":
        let known = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"], want = p["protocolVersion"] as? String ?? ""
        reply(id, "result", ["protocolVersion": known.contains(want) ? want : known[0], "capabilities": ["tools": [String: Any]()], "serverInfo": ["name": "futures-ai", "version": "1.0.0"],
                             "instructions": "Read-only view of Futures AI. If mode is 'simulated', say so whenever you quote a value. If quality.ok is false, do not present the values as current."] as [String: Any])
    case "ping": reply(id, "result", [String: Any]())
    case "tools/list": reply(id, "result", ["tools": toolDefs()])
    case "tools/call":
        do {
            let r = try call(p["name"] as? String ?? "", p["arguments"] as? [String: Any] ?? [:])
            let t = String(decoding: try JSONSerialization.data(withJSONObject: r, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]), as: UTF8.self)
            reply(id, "result", ["content": [["type": "text", "text": t]], "isError": false] as [String: Any])
        } catch { reply(id, "result", ["content": [["type": "text", "text": (error as? ToolError)?.m ?? error.localizedDescription]], "isError": true] as [String: Any]) }
    default: reply(id, "error", ["code": -32601, "message": "Method not found"])
    }
}
