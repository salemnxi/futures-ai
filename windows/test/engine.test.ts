import { test } from "node:test";
import assert from "node:assert/strict";
import { stats, wilson } from "../src/core/stats";
import { MarketEngine } from "../src/core/engine";
import { SimMarket } from "../src/core/sim";
import { SEC, nowUs, rnd } from "../src/core/time";
import { DataKind, EntryZone, Scenario, buyShare, ev, sign, text } from "../src/core/types";
import { T0, t } from "./util";

const engine = (kind: DataKind = "live") => { const e = new MarketEngine("GC"); e.setSource({ provider: "test", contract: "GCG7", kind, hasMBO: true }); return e; };
const warm = (e: MarketEngine, seed = 3, minutes = 90) => { const m = new SimMarket("GC", seed); e.processAll(m.snapshot(T0)); for (let i = 1; i <= minutes * 60; i++) e.processAll(m.step(T0 + i * SEC, 1)); return m; };
test("quality gate", () => {
  const e = engine(); assert.equal(e.quality(0).ok, false); warm(e); assert.ok(e.quality(e.now).ok); assert.equal(e.quality(e.now, e.lastRecv + 16 * SEC).ok, false, "stale");
  e.process(ev(e.now, e.now, { k: "gap", why: "x" })); assert.equal(e.quality(e.now).ok, false); assert.equal(e.snapshot().sellLiquidity.length, 0, "an incomplete book is not shown"); const d = engine("delayed"); warm(d); assert.equal(d.quality(d.now).ok, false, "delayed data gives no signals");
});
test("an empty engine shows nothing", () => { const s = engine().snapshot(nowUs()); assert.equal(s.quality.ok, false); assert.equal(s.price, undefined); assert.equal(buyShare(s.pressure[0]), undefined); assert.equal(s.zones.buy, undefined); });
test("late data stops the signals", () => { const e = engine(), m = warm(e); for (const x of m.step(e.now + SEC, 1)) { x.recv += 5 * SEC; e.process(x); } assert.ok(e.quality(e.now).reasons.some(r => r.includes("تأخر"))); });
test("a gap cancels the scenario and stops new ones", () => {
  const e = engine("simulated"), seen: Scenario[] = [], m = new SimMarket("GC", 11); let i = 0; e.onScenario = s => seen.push(s); e.processAll(m.snapshot(T0));
  while (e.scenario?.status !== "active" && i < 6 * 3600) e.processAll(m.step(T0 + ++i * SEC, 1)); assert.equal(e.scenario?.status, "active");
  e.process(ev(e.now, e.now, { k: "gap", why: "انقطاع" })); const n = seen.length; for (let k = 0; k < 1800; k++) e.processAll(m.step(T0 + ++i * SEC, 1)); assert.equal(seen[n].status, "cancelled"); assert.equal(seen.length, n + 1);
});
test("every active scenario has its evidence, a stop behind it and a far enough target", () => {
  let seen = 0;
  for (let seed = 20; seed < 24; seed++) {
    const e = engine("simulated");
    e.onScenario = s => {
      if (s.status !== "active") return; seen++; const d = sign(s.direction), worst = d > 0 ? s.entryHigh : s.entryLow; assert.ok(s.evidence.filter(x => x.required).every(x => x.met)); assert.ok(new Set(s.evidence.filter(x => x.met).map(x => x.group)).size >= 3);
      assert.ok((s.entryLow - s.invalidation) * d > 0 && (s.entryHigh - s.invalidation) * d > 0); assert.ok((s.targets[0].price - worst) * d + 1e-9 >= Math.abs(worst - s.invalidation)); assert.ok(s.targets[0].basis);
    }; warm(e, seed, 360);
  }
  assert.ok(seen > 5);
});
test("important news blocks scenarios", () => { const e = engine("simulated"); let n = 0; e.onScenario = () => { n++; }; e.newsConnected = true; e.news = Array.from({ length: 40 }, (_, i) => ({ id: `${i}`, title: "CPI", country: "US", time: T0 + i * 600 * SEC, impact: 1, source: "t", isCalendar: true })); warm(e, 20, 360); assert.equal(n, 0); });
test("every shown value has a source", () => {
  const e = engine("simulated"); warm(e); const s = e.snapshot(), ids = new Set(s.provenance.map(p => p.id)); assert.ok(ids.has("السعر الحالي")); assert.equal(s.sellLiquidity.length, 3); assert.equal(s.buyLiquidity.length, 3);
  for (const l of s.sellLiquidity) { assert.ok(ids.has(`سيولة بيع ${text("GC", l.price)}`)); assert.ok(l.distance > 0); } assert.ok(s.provenance.every(p => p.source && p.method && p.eventTime > 0 && p.value));
});
test("liquidity pressure counts the same distance on both sides", () => {
  const e = engine("simulated"), m = new SimMarket("GC", 3), t0 = t("2026-12-15T10:00:00Z"); e.processAll(m.snapshot(t0)); assert.equal(e.snapshot().bookPressure, undefined); for (let i = 1; i <= 7200; i++) e.processAll(m.step(t0 + i * SEC, 1));
  const s = e.snapshot(), b = s.bookPressure!, n = rnd(b.range * 10); let bid = 0, ask = 0; for (let i = 0; i < n; i++) { bid += e.book.bids.get(e.book.bestBid! - i)?.size ?? 0; ask += e.book.asks.get(e.book.bestAsk! + i)?.size ?? 0; }
  assert.ok(b.buyShare > 0 && b.buyShare < 1 && b.before !== undefined); assert.ok(Math.abs(bid - b.bid) <= bid / 5 && Math.abs(ask - b.ask) <= ask / 5); assert.ok(s.provenance.some(p => p.id === "ضغط السيولة")); assert.equal(new MarketEngine("NQ").snapshot().bookPressure, undefined);
});
for (const sym of ["GC", "NQ"] as const) test(`entry zones are consistent and never move: ${sym}`, () => {
  const e = new MarketEngine(sym), m = new SimMarket(sym, 5), t0 = t("2026-12-14T23:30:00Z"), ids = new Map<string, EntryZone>(); let seen = 0, touched = 0; e.setSource({ provider: "t", contract: "SIM", kind: "simulated", hasMBO: true }); e.onAlert = a => { if (a.kind === "entryZone") touched++; }; e.processAll(m.snapshot(t0));
  for (let i = 1; i <= 20 * 3600; i++) {
    e.processAll(m.step(t0 + i * SEC, 1)); if (i % 60 !== 30) continue; const s = e.snapshot(), z = s.zones; if (i < 3500) assert.ok(!z.buy && !z.sell && z.blocked);
    for (const x of [z.buy, z.sell]) if (x) {
      seen++; const d = sign(x.direction); assert.ok(x.low < x.high && x.basis.length >= 2 && x.targets.length); assert.ok((d > 0 ? x.low - x.invalidation : x.invalidation - x.high) > 0); for (const g of x.targets) assert.ok((d > 0 ? g.price - x.high : x.low - g.price) > 0); assert.ok((s.price! - x.invalidation) * d > 0);
      const o = ids.get(x.id); if (o) assert.deepEqual([o.low, o.high, o.invalidation, o.targets], [x.low, x.high, x.invalidation, x.targets]); ids.set(x.id, x);
    }
  }
  assert.ok(seen > 50 && touched > 0); const n = e.now;
  // A release in five minutes, then lost data: both remove every zone and say why.
  e.news = [{ id: "x", title: "CPI", country: "US", time: n + 300 * SEC, impact: 1, source: "t", isCalendar: true }]; const z = e.snapshot().zones; assert.ok(!z.buy && z.blocked?.includes("CPI")); e.news = []; const s = e.snapshot(n + 60 * SEC).zones; assert.ok(!s.buy && !s.sell && s.blocked);
});
test("performance needs a hundred unseen trades", () => {
  assert.ok(Math.abs(wilson(50, 100)![0] - 0.4038) < 1e-3); const x = (n: number) => Array.from({ length: n }, (_, i) => ({ strategy: "vwapReclaim" as const, direction: "long" as const, date: "", session: "", trending: true, nearNews: false, entryTs: 0, exitTs: i, entry: 1, exit: 1, outcome: "target" as const, r: 1, netUSD: 1 }));
  assert.equal(stats("a", x(99)).sufficient, false); assert.equal(stats("a", x(100)).sufficient, true);
});
