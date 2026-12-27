// Read-only MCP server over stdio. It reads files the app writes; it opens no port, holds no key and has no tool that changes anything.
import { join } from "node:path";
import { createInterface } from "node:readline";
import { MIN_SAMPLE, displayable } from "./core/stats";
import { Fmt, SEC, nowUs } from "./core/time";
import { MarketSnapshot } from "./core/types";
import type { StateFile } from "./services/hub";
import { AppPaths, readJson } from "./services/paths";
import { loadReports } from "./services/reports";
import { Store } from "./services/store";

type Obj = Record<string, unknown>;
const sym: Obj = { type: "object", properties: { symbol: { type: "string", enum: ["GC", "NQ"], description: "Instrument. Omit for both." } }, additionalProperties: false }, none: Obj = { type: "object", properties: {}, additionalProperties: false };
const tool = (name: string, description: string, inputSchema: Obj) => ({ name, description, inputSchema, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false } });
const TOOLS = [
  tool("get_market_state", "Current price, change, data quality, buy/sell pressure, volatility and trend context. Check mode: 'simulated' values are not market prices; in 'free_reference' mode the quotes are spot gold and the QQQ fund, not futures.", sym),
  tool("get_liquidity", "Three strongest visible resting sell and buy levels, with observed contracts, distance and state.", sym),
  tool("get_sessions", "Session highs and lows (Asia, London, New York, full day, previous day, weeks).", sym),
  tool("get_scenarios", "Current scenario per instrument, with evidence, invalidation and targets.", sym),
  tool("get_scenario_history", "Last recorded scenarios for the active mode.", none),
  tool("get_backtest_results", "Back test reports. Performance numbers are withheld unless they come from historical data with a sufficient test sample.", none),
  tool("get_provenance", "Source, formula and event time of each displayed value.", sym),
];
const PARTS: Record<string, (x: MarketSnapshot) => Obj> = {
  get_market_state: x => ({ price: x.price ?? null, change_pct: x.changePct ?? null, pressure: x.pressure, context: x.context, profile: x.profile ?? null, flow: x.flow }),
  get_liquidity: x => ({ book_pressure: x.bookPressure ?? null, sell: x.sellLiquidity, buy: x.buyLiquidity, coverage: x.bookCoverage ?? null }),
  get_sessions: x => ({ sessions: x.sessions, weeks: x.extendedSessions }),
  get_scenarios: x => ({ scenario: x.scenario ?? null, entry_zones: x.zones }),
  get_provenance: x => ({ values: x.provenance }),
};
function call(name: string, a: Obj): unknown {
  if (name === "get_backtest_results") return loadReports().slice(0, 20).map(r => displayable(r) ? r : { id: r.id, symbol: r.symbol, kind: r.kind, test_trades: r.trades, withheld: `Not shown: simulated data or test sample below ${MIN_SAMPLE}.`, notes: r.notes });
  const part = PARTS[name]; if (!part && name !== "get_scenario_history") throw new Error(`Unknown tool ${name}`);
  const s: StateFile | undefined = readJson(AppPaths.state); if (!Array.isArray(s?.markets)) throw new Error("No state yet. Open Futures AI first.");
  if (!part) { const st = new Store(join(AppPaths.root, s.mode === "simulated" ? "demo.sqlite" : "live.sqlite"), true); try { return { mode: s.mode, scenarios: st.scenarios(50) }; } finally { st.close(); } }
  const now = nowUs(), age = (now - s.generatedAt) / SEC, main = name === "get_market_state";
  return {
    mode: s.mode, feed: s.feed, age_seconds: Math.round(age * 10) / 10, stale: age > 5,
    markets: s.markets.filter(x => a.symbol === undefined || x.symbol === a.symbol).map(x => ({ symbol: x.symbol, source: x.source ?? null, quality: x.quality, dubai_time: Fmt.dateTime(x.generatedAt), ...part(x) })),
    free_reference_quotes: main ? s.freeQuotes ?? null : null, upcoming_events: main ? s.news.filter(n => n.isCalendar && n.time > now).slice(0, 8) : null,
  };
}
const reply = (id: unknown, r: Obj) => { process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id, ...r }) + "\n"); };
function handle(line: string) {
  let m: any; try { m = JSON.parse(line); } catch { return reply(null, { error: { code: -32700, message: "Parse error" } }); }
  if (m?.id === undefined || m.id === null || typeof m.method !== "string") return; // notifications need no answer
  const p = m.params ?? {}, known = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
  if (m.method === "initialize") reply(m.id, { result: { protocolVersion: known.includes(p.protocolVersion) ? p.protocolVersion : known[0], capabilities: { tools: {} }, serverInfo: { name: "futures-ai", version: "1.0.0" },
    instructions: "Read-only view of Futures AI. If mode is 'simulated', say so whenever you quote a value. If quality.ok is false, do not present the values as current." } });
  else if (m.method === "ping") reply(m.id, { result: {} });
  else if (m.method === "tools/list") reply(m.id, { result: { tools: TOOLS } });
  else if (m.method === "tools/call") {
    let text: string, isError = false; try { text = JSON.stringify(call(String(p.name ?? ""), p.arguments ?? {})); } catch (e) { text = (e as Error).message; isError = true; }
    reply(m.id, { result: { content: [{ type: "text", text }], isError } });
  } else reply(m.id, { error: { code: -32601, message: "Method not found" } });
}
createInterface({ input: process.stdin }).on("line", l => { if (l) handle(l); });
