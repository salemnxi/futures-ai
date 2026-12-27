import { after, test } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { AddressInfo } from "node:net";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MarketEngine } from "../src/core/engine";
import { Range, SessionEngine } from "../src/core/sessions";
import { Fmt, HOUR, SEC, civil } from "../src/core/time";
import { AlertEvent, AlertKind, NewsItem } from "../src/core/types";
import { AlertGate } from "../src/services/alertgate";
import { ClaudeClient, payload, readAnswer } from "../src/services/claude";
import { FinancialJuice } from "../src/services/financialjuice";
import { finishedDay, gold, goldDay, interval, qqq, qqqDay } from "../src/services/freequotes";
import { setFetch } from "../src/services/http";
import { Hub, Output } from "../src/services/hub";
import { parseLevels } from "../src/services/levelimport";
import { bea, builtIn, clock, fed, headlines, merge } from "../src/services/officialnews";
import { AppPaths } from "../src/services/paths";
import { redact } from "../src/services/redact";
import { defaultSettings, loadSettings, parseSettings, saveSettings } from "../src/services/settings";
import { Store } from "../src/services/store";
import { T0, t, until } from "./util";

const dir = mkdtempSync(join(tmpdir(), "futures-")); process.env.FUTURES_HOME = dir; after(() => rmSync(dir, { recursive: true, force: true }));
test("the log hides keys, and sessions restore only for the same contract", () => {
  const s = new Store(join(dir, "a.sqlite")); s.log("info", "x", "key db-ABCDEF123456 token=abcdefgh"); assert.doesNotMatch(s.logs()[0].message, /ABCDEF|abcdefgh/); assert.doesNotMatch(redact("x sk-ant-abc12345 Authorization: Zm9vYmFy"), /abc12345|Zm9v/);
  const r: Range = { id: "day", start: T0, end: T0 + 23 * HOUR, high: 10, low: 5, complete: true, highBroken: false, lowBroken: false, highRejected: false, lowRejected: false }; s.saveSessions([r], "GCG7", T0 + HOUR); assert.equal(s.sessions("GCJ7", T0 + 2 * HOUR).length, 0, "another expiry is never compared");
  assert.equal(s.sessions("GCG7", T0 + HOUR + 60 * SEC)[0].complete, true); assert.equal(s.sessions("GCG7", T0 + 2 * HOUR)[0].complete, false, "an hour was missed"); s.close();
  const e = new SessionEngine(); e.restore([{ ...r, start: t("2026-12-15T23:00:00Z"), end: t("2026-12-16T22:00:00Z"), high: 120, low: 80 }]); e.trade(T0, 100, 3); assert.equal(e.ranges.get("day")!.length, 1); assert.equal(e.ranges.get("day")![0].high, 120);
});
test("alerts do not repeat or flood", () => {
  const a = (kind: AlertKind, key: string, s: number): AlertEvent => ({ kind, key, title: "", body: "", ts: T0 + s * SEC }), g = new AlertGate(), h = new AlertGate(); assert.ok(g.allow(a("liquidityNear", "x", 0))); assert.ok(!g.allow(a("liquidityNear", "x", 60))); assert.ok(g.allow(a("liquidityNear", "x", 1801)));
  assert.equal(Array.from({ length: 10 }, (_, i) => h.allow(a("sessionBreak", `${i}`, i))).filter(Boolean).length, 4); assert.ok(h.allow(a("dataLoss", "d", 11))); assert.ok(!new AlertGate([]).allow(a("dataLoss", "d", 0)));
});
test("FinancialJuice messages", () => {
  const c = new FinancialJuice("k", "both"), br: NewsItem[] = []; let items: NewsItem[] = []; c.onItems = i => { items = i; }; c.onBreaking = i => br.push(i); const cal = (actual: string | null) => ({ seq: 5, type: "calendar", event: "changed", data: { id: 7, title: "US CPI", country: "US", timeUtc: new Date(Date.now() + 600_000).toISOString(), impact: 1, actual, forecast: "3%", previous: "3.1%" } });
  c.message(cal(null)); assert.equal(items[0].title, "US CPI"); assert.equal(items[0].actual, undefined); assert.equal(br.length, 0); c.message(cal("2.9%")); assert.equal(br[0].actual, "2.9%"); c.message({ seq: 6, type: "calendar", event: "deleted", data: { id: 7 } }); assert.equal(items.length, 0);
});
test("Claude cannot introduce numbers", () => {
  const p = { entry: [2345.6, 2346.1], buy_pct: 61 }, r = (summary: string, stop_reason = "end_turn") => readAnswer({ stop_reason, content: [{ type: "text", text: JSON.stringify({ summary }) }] }, p);
  assert.ok(r("الضغط الشرائي 61% قرب 2,345.6")); assert.throws(() => r("الهدف 2360")); assert.throws(() => r("احتمال ٨٠٪")); assert.throws(() => r("نص", "refusal")); assert.throws(() => r("نص", "schema_enforcement_failed"));
  const keys = ["instrument", "data_kind", "market_state", "trend_15m", "trend_60m", "pressure", "scenario"]; assert.ok(Object.keys(payload(new MarketEngine("GC").snapshot())).every(k => keys.includes(k)));
});
test("the request to Claude carries only the summary", async () => {
  let head: Record<string, unknown> = {}, body: any; const srv = createServer((q, a) => { head = q.headers; let b = ""; q.on("data", d => { b += d; }); q.on("end", () => { body = JSON.parse(b); a.setHeader("content-type", "application/json"); a.end(JSON.stringify({ id: "m", type: "message", role: "assistant", model: "x", stop_reason: "end_turn", content: [{ type: "text", text: '{"summary":"السوق في نطاق"}' }], usage: { input_tokens: 1, output_tokens: 1 } })); }); });
  await new Promise<void>(r => srv.listen(0, "127.0.0.1", r)); const c = new ClaudeClient("sk-ant-test", `http://127.0.0.1:${(srv.address() as AddressInfo).port}`); assert.equal(await c.explain(new MarketEngine("GC").snapshot()), "السوق في نطاق"); srv.close();
  assert.equal(head.authorization, "Bearer sk-ant-test"); assert.equal(body.model, "claude-opus-5-6"); assert.equal(body.messages.length, 1); assert.equal(body.output_config.format.type, "json_schema"); assert.equal(body.tools, undefined);
});
test("level import", () => { assert.equal(parseLevels("instrument,name,price\r\nNDX,Call Wall,25000\r\nQQQ,Zero Gamma,600.5\r\n").length, 2); assert.throws(() => parseLevels("NDX,Call Wall,abc")); assert.throws(() => parseLevels("NDX,Call Wall,")); assert.throws(() => parseLevels("")); });
test("built-in calendar dates and clock changes", () => {
  const m = new Map(builtIn().map(x => [x.id, x.time])), eq = (k: string, v: string) => assert.equal(m.get(k), t(v)); eq("nfp-2027-01-08", "2027-01-08T13:30:00Z"); eq("cpi-2027-07-14", "2027-07-14T12:30:00Z"); eq("fomc-2027-01-27", "2027-01-27T19:00:00Z"); eq("fomc-2027-03-17", "2027-03-17T18:00:00Z"); assert.equal(Fmt.shortTime(m.get("nfp-2027-01-08")!), "17:30");
  // Every built-in date is a weekday, which catches most copying mistakes.
  for (const x of builtIn()) { const d = civil("America/New_York", x.time).wd; assert.ok(d >= 1 && d <= 5, x.id); }
});
test("Federal Reserve and BEA calendars", () => {
  const e = (title: string, time: string, month: string, days: string, type: string) => ({ title, time, month, days, type }), x = fed({ events: [e("FOMC Minutes", "2:00 p.m.", "2026-12", "30", "FOMC"), e("FOMC Meeting", "2:00 p.m.", "2027-01", " 27", "FOMC"), e("Speech - Vice Chair for Supervision A B", "12:15 p.m.", "2027-01", "5", "Speeches"), e("Speech - Chair C D", "9:00 a.m.", "2027-01", "6", "Speeches"), e("H.15", "4:15 p.m.", "2027-01", "5", "Stat"), { type: "FOMC", title: "broken" }, e("FOMC Meeting", "", "2027-01", "26-27", "FOMC")] });
  assert.equal(x.length, 4); assert.equal(x[0].time, t("2026-12-30T19:00:00Z")); assert.equal(x[1].id, "fomc-2027-01-27"); assert.deepEqual([x[2].time, x[2].impact, x[3].impact], [t("2027-01-05T17:15:00Z"), 2, 1]); assert.equal(fed(undefined).length, 0); assert.deepEqual(clock("12:00 a.m."), [0, 0]); assert.equal(merge(x, []).filter(i => i.id === "fomc-2027-01-27").length, 1);
  const b = bea({ file: "x", "Gross Domestic Product": { release_dates: ["2027-01-29T13:30:00+00:00"] } }); assert.deepEqual(b.map(i => i.id), ["gdp-2027-01-29"]); const m = merge([], b); assert.equal(m.filter(i => i.source === "BEA").length, 1); assert.ok(m.some(i => i.id === "cpi-2027-01-13"));
});
test("RSS headlines link only to the publisher", () => {
  const x = headlines(`<?xml version="1.0"?><rss><channel><title>Feed</title><item><title>Rates &amp; policy</title><link><![CDATA[https://www.federalreserve.gov/a.htm]]></link><pubDate><![CDATA[Wed, 9 Dec 2026 19:00:00 GMT]]></pubDate></item><item><title>Other</title><link>https://evil.example/x</link><pubDate>Wed, 23 Dec 2026 08:30:00 EST</pubDate></item><item><title>No date</title></item></channel></rss>`, "Federal Reserve", "www.federalreserve.gov", true);
  assert.equal(x.length, 2); assert.deepEqual([x[0].title, x[0].time, x[0].url, x[0].isCalendar], ["Rates & policy", t("2026-12-09T19:00:00Z"), "https://www.federalreserve.gov/a.htm", false]); assert.deepEqual([x[1].time, x[1].url], [t("2026-12-23T13:30:00Z"), undefined]);
});
test("free reference prices", () => {
  const g = { currency: "USD", price: 100.5, symbol: "XAU", updatedAt: "2026-12-27T14:33:46Z" }; assert.equal(gold(g, 1)?.price, 100.5); assert.equal(gold(g, 1)?.sourceTime, t("2026-12-27T14:33:46Z")); assert.equal(gold({ ...g, currency: "EUR" }, 1), undefined);
  const q = qqq({ symbol: "QQQ", close: "110", previous_close: "100", timestamp: 5, last_quote_at: 9 }, 1)!; assert.equal(q.price, 110); assert.ok(Math.abs(q.changePct! - 10) < 1e-9); assert.equal(q.sourceTime, 9 * SEC); assert.equal(qqq({ code: 401, status: "error" }, 1), undefined);
  let n = 0; for (let at = t("2026-12-28T05:00:00Z"), end = at + 24 * HOUR; at < end; at += interval("NQ", at) * SEC) n++; assert.ok(n < 500, "800 a day is the free limit for Nasdaq");
  assert.deepEqual(goldDay({ open: 100, high: 110, low: 90, close: 105 }, "d"), { symbol: "GC", high: 110, low: 90, close: 105, day: "d", source: "gold-api.com" }); assert.equal(goldDay({ error: "No x-api-key header." }, "d"), undefined);
  const v = { values: [{ datetime: "2026-12-24", high: "12", low: "8", close: "10" }, { datetime: "2026-12-23", high: "22", low: "18", close: "20" }] }; assert.equal(qqqDay(v, t("2026-12-24T18:00:00Z"))?.high, 22); assert.equal(qqqDay(v, t("2026-12-24T22:00:00Z"))?.high, 12);
  // Sunday: the last finished gold day is Thursday, because Friday was Christmas.
  const w = finishedDay(t("2026-12-27T14:00:00Z"))!; assert.ok(w.end <= t("2026-12-24T23:00:00Z") && w.end > t("2026-12-24T12:00:00Z"));
});
test("settings survive old, partial and broken files", () => {
  const d = defaultSettings(); assert.equal(d.source, "free", "the default is a labelled reference price, never simulation"); assert.deepEqual(parseSettings(JSON.parse(JSON.stringify(d))), d);
  const s = parseSettings({ source: "bridge", newsEnabled: true, bridgePort: 5000, configs: { GC: { minEvidenceGroups: 4, pressureConfirm: "x" } }, sessions: [{ id: "asia", tz: "Nowhere/X" }] }); assert.deepEqual([s.source, s.bridgePort, s.newsSource, s.alerts.length, s.configs.GC.minEvidenceGroups, s.configs.GC.pressureConfirm, s.sessions.length], ["bridge", 5000, "official", 8, 4, 0.55, 3]);
  saveSettings(s); assert.deepEqual(loadSettings(), s); writeFileSync(AppPaths.settings, "{broken"); assert.deepEqual(loadSettings(), d);
});
test("the hub: no price without a source, a reference price stays apart, simulation is marked", async c => {
  setFetch(async u => u.includes("gold-api.com/price") ? new Response(JSON.stringify({ currency: "USD", price: 100.5, symbol: "XAU", updatedAt: new Date().toISOString() })) : new Response("", { status: 503 }));
  let o: Output | undefined; const h = new Hub({ ...defaultSettings(), source: "none" }, () => undefined), notes: AlertEvent[] = [];
  c.after(() => h.stop()); h.onOutput = x => { o = x; }; h.onNotify = a => notes.push(a); h.start(); await until(() => !!o); assert.equal(o!.markets.GC.price, undefined); assert.deepEqual(o!.free, {});
  o = undefined; h.apply({ ...defaultSettings(), source: "free" }); await until(() => o?.free.GC !== undefined, 5); assert.equal(o!.free.GC!.price, 100.5); assert.equal(o!.markets.GC.price, undefined, "a reference price never reaches the engines"); assert.ok(o!.markets.GC.zones.blocked); assert.match(o!.freeErrors.NQ!, /Twelve Data/);
  await until(() => JSON.parse(readFileSync(AppPaths.state, "utf8")).mode === "free_reference", 5);
  o = undefined; h.apply({ ...defaultSettings(), source: "demo" }); await until(() => o?.markets.GC.quality.ok === true, 40); assert.equal(o!.markets.GC.source!.kind, "simulated"); await until(() => JSON.parse(readFileSync(AppPaths.state, "utf8")).mode === "simulated", 5); assert.ok(notes.every(a => a.title.startsWith("[محاكاة]")));
});
