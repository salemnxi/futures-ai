import { test } from "node:test";
import assert from "node:assert/strict";
import { newBar } from "../src/core/bars";
import { AbsorptionEngine, IcebergEngine, Level, LiquidityEngine, OrderBook, PressureEngine, VolumeProfileEngine, largest } from "../src/core/flow";
import { IntermarketEngine } from "../src/core/intermarket";
import { stacked } from "../src/core/levels";
import { CME, DEFAULT_SESSIONS, FRAMES, FULL_DAY, SessionEngine, isTrading, remaining, timerText, windowOf } from "../src/core/sessions";
import { SplitMix } from "../src/core/sim";
import { HOUR, MIN, SEC, rnd } from "../src/core/time";
import { INST, Side, buyShare, exactTicks, text, windowComplete } from "../src/core/types";
import { T0, t } from "./util";

test("tick sizes differ and off-tick prices are refused", () => {
  assert.equal(INST.GC.tickSize, 0.1); assert.equal(INST.NQ.tickSize, 0.25); assert.equal(INST.GC.tickValue, 10); assert.equal(INST.NQ.tickValue, 5); assert.equal(exactTicks("GC", 1234.5), 12345);
  assert.equal(exactTicks("GC", 1234.55), undefined); assert.equal(exactTicks("NQ", 100.1), undefined); assert.equal(exactTicks("NQ", NaN), undefined); assert.equal(text("NQ", 12345.25), "12,345.25");
});
test("order book equals a brute force book", () => {
  const g = new SplitMix(5), b = new OrderBook(), ref = new Map<number, [Side, number, number]>(), px = (s: Side) => s === "B" ? 1000 - g.int(1, 80) : 1000 + g.int(1, 80);
  for (let i = 0; i < 20000; i++) {
    const act = g.int(0, 3);
    if (act <= 1 || !ref.size) { const s: Side = g.int(0, 1) ? "A" : "B", p = px(s), z = g.int(1, 20); b.apply("A", i + 1, s, p, z); ref.set(i + 1, [s, p, z]); }
    else {
      const k = [...ref.keys()][g.int(0, ref.size - 1)], o = ref.get(k)!;
      if (act === 2) { const p = px(o[0]), z = g.int(1, 20); b.apply("M", k, o[0], p, z); ref.set(k, [o[0], p, z]); } else { const c = g.int(1, o[2]); b.apply("C", k, o[0], o[1], c); if (c === o[2]) ref.delete(k); else ref.set(k, [o[0], o[1], o[2] - c]); }
    }
    if (i % 500 === 0) for (const s of ["B", "A"] as Side[]) {
      const lv = new Map<number, Level>(); for (const o of ref.values()) if (o[0] === s) { const l = lv.get(o[1]) ?? { size: 0, orders: 0 }; l.size += o[2]; l.orders++; lv.set(o[1], l); }
      assert.deepEqual(new Map([...(s === "B" ? b.bids : b.asks)].sort((x, y) => x[0] - y[0])), new Map([...lv].sort((x, y) => x[0] - y[0]))); if (lv.size) assert.equal(s === "B" ? b.bestBid : b.bestAsk, (s === "B" ? Math.max : Math.min)(...lv.keys()));
    }
  }
  assert.equal(b.orphanCount, 0); b.apply("C", 999_999, "B", 1, 1); assert.equal(b.orphanCount, 1);
});
test("crossed book is noticed", () => { const b = new OrderBook(); b.set("B", 10, 5); b.set("A", 11, 5); assert.equal(b.isCrossed, false); b.set("B", 11, 1); assert.equal(b.isCrossed, true); b.set("B", 11, 0); assert.equal(b.bestBid, 10); });
test("pressure counts only the reported aggressor", () => {
  const p = new PressureEngine(); p.add(T0, 30, "buy"); p.add(T0 + 10 * SEC, 10, "sell"); p.add(T0 + 20 * SEC, 7, "unknown");
  const w = p.window(1, T0 + 30 * SEC); assert.deepEqual([w.buy, w.sell, w.unknown], [30, 10, 7]); assert.equal(buyShare(w), 0.75); assert.equal(windowComplete(w), false);
  const l = p.window(1, T0 + 65 * SEC); assert.deepEqual([l.buy, l.sell], [0, 10]); assert.equal(windowComplete(l), true); assert.equal(buyShare(p.window(1, T0 + 2 * HOUR)), undefined, "no trades means no percentage");
  const q = new PressureEngine(); for (let i = 0; i < 120; i++) q.add(T0 + i * SEC, 1, i < 60 ? "sell" : "buy"); const x = q.window(1, T0 + 119 * SEC); assert.equal(buyShare(x), 1); assert.equal(x.prevBuyShare, 0);
});
test("volume profile", () => {
  const v = new VolumeProfileEngine(); for (const [p, z] of [[100, 10], [101, 20], [102, 50], [103, 15], [104, 5]]) v.add(p, z);
  assert.ok(Math.abs(v.vwap! - 101.85) < 1e-9); const a = v.valueArea()!; assert.equal(a.poc, 102); assert.ok(a.val <= 101 && a.vah >= 102); let s = 0; for (let p = a.val; p <= a.vah; p++) s += v.volume.get(p) ?? 0; assert.ok(s >= 70);
});
test("stacked imbalance", () => {
  const b = { ...newBar(0, 10), high: 15, close: 15 }; for (let p = 10; p <= 14; p++) b.footprint.set(p, [p <= 13 ? 5 : 0, p >= 11 ? 30 : 0]);
  assert.deepEqual(stacked(b, 3, 3, 10), { buy: [11, 12, 13, 14], sell: [] });
});
test("absorption is reported once, after price leaves the level", () => {
  const a = new AbsorptionEngine(); for (let i = 0; i < 20; i++) a.add(T0 + i * SEC, 100, 10, "sell"); assert.equal(a.detect(T0 + 20 * SEC, 60, 4, 10).length, 0); a.add(T0 + 21 * SEC, 103, 1, "buy");
  assert.deepEqual(a.detect(T0 + 22 * SEC, 60, 4, 10), [{ price: 100, size: 200, dir: "long" }]); assert.equal(a.detect(T0 + 23 * SEC, 60, 4, 10).length, 0); assert.equal(a.detect(T0 + 23 * SEC, 60, 4).length, 0);
});
test("iceberg needs more than the displayed size", () => {
  const e = new IcebergEngine(), o = { side: "B" as Side, price: 100, size: 10 }; assert.equal(e.fill(1, 10, o), undefined); const h = e.fill(1, 5, o); assert.equal(h?.executed, 15); assert.equal(h?.shown, 10); assert.equal(e.fill(1, 5, o), undefined); assert.equal(e.fill(2, 5), undefined);
});
test("strongest levels and their states", () => {
  const b = new OrderBook(), l = new LiquidityEngine(); for (let i = 1; i <= 50; i++) { b.set("A", 1000 + i, 5); b.set("B", 1000 - i, 5); }
  for (const [p, z] of [[1005, 100], [1006, 90], [1030, 80], [1049, 70]]) b.set("A", p, z); for (const p of [990, 980, 970]) b.set("B", p, 60); l.sample(b, T0);
  const a = l.strongest(b, "A", "GC", 100, T0, 3); assert.deepEqual(a.map(x => x.size), [70, 80, 100], "1006 is part of the 1005 zone; no range limit"); assert.ok(Math.abs(a[0].distance - 4.9) < 1e-9);
  b.set("B", 990, 90); b.set("B", 980, 30); b.set("B", 970, 30); l.trade(T0 + 20 * SEC, 970, 30); l.sample(b, T0 + 30 * SEC); assert.deepEqual(l.strongest(b, "B", "GC", 100, T0 + 30 * SEC, 3).map(x => x.state), ["growing", "pulling", "filling"]);
  const g = new SplitMix(9), m = new Map<number, Level>(); for (let p = 0; p < 3000; p++) m.set(p, { size: g.int(1, 200), orders: 1 });
  const s = [...m].sort((x, y) => y[1].size - x[1].size || Math.abs(x[0] - 1500) - Math.abs(y[0] - 1500) || x[0] - y[0]).slice(0, 25).map(x => x[0]); assert.deepEqual(largest(m, 25, 1500).map(x => x[0]), s);
});
test("sessions follow clock changes", () => {
  const [asia, lon, ny] = DEFAULT_SESSIONS, eq = (s: typeof asia, at: string, start: string) => assert.equal(windowOf(s, t(at))!.start, t(start));
  eq(lon, "2026-01-14T12:00:00Z", "2026-01-14T08:00:00Z"); eq(lon, "2026-07-15T12:00:00Z", "2026-07-15T07:00:00Z"); eq(ny, "2026-01-14T15:00:00Z", "2026-01-14T13:00:00Z"); eq(asia, "2026-07-15T01:00:00Z", "2026-07-15T00:00:00Z");
  // US clocks change on 8 March 2026, UK clocks on 29 March: three weeks with a different gap.
  eq(ny, "2026-03-18T15:00:00Z", "2026-03-18T12:00:00Z"); eq(lon, "2026-03-18T12:00:00Z", "2026-03-18T08:00:00Z"); assert.equal(windowOf(lon, t("2026-01-14T20:00:00Z")), undefined);
});
test("exchange day, week and calendar", () => {
  assert.deepEqual(windowOf(FULL_DAY, t("2026-12-16T02:00:00Z")), { start: t("2026-12-15T23:00:00Z"), end: t("2026-12-16T22:00:00Z") });
  assert.equal(CME.weekStart(t("2026-12-16T12:00:00Z")), t("2026-12-13T23:00:00Z")); assert.equal(CME.weekStart(t("2026-12-13T23:30:00Z")), t("2026-12-13T23:00:00Z")); assert.equal(CME.weekStart(t("2026-12-13T22:30:00Z")), t("2026-12-06T23:00:00Z")); assert.equal(CME.tradeDate(t("2026-12-15T23:30:00Z")), "2026-12-16");
  assert.equal(CME.state(t("2026-12-19T12:00:00Z")).s, "weekend"); assert.equal(CME.state(t("2026-12-16T22:30:00Z")).s, "dailyBreak"); assert.deepEqual(CME.state(t("2027-01-01T15:00:00Z")), { s: "holiday", name: "رأس السنة" }); assert.ok(isTrading(CME.state(t("2027-01-18T15:00:00Z")))); assert.equal(CME.state(t("2026-12-16T15:00:00Z")).s, "open");
  assert.equal(CME.tradingHours(t("2026-12-18T22:00:00Z"), t("2026-12-20T23:00:00Z")), 0); assert.equal(CME.nextOpen(t("2026-12-27T14:23:00Z")), t("2026-12-27T23:00:00Z"), "Monday 03:00 in Dubai"); assert.equal(CME.nextOpen(t("2026-12-31T22:30:00Z")), t("2027-01-03T23:00:00Z"), "New Year then weekend");
});
test("session high, low, break and rejection", () => {
  const s = new SessionEngine(), o = t("2026-12-16T08:00:00Z"), after = t("2026-12-16T17:00:00Z"), has = (ts: number, p: number, e: string, price: number) => s.trade(ts, p, 3).some(x => x.e === e && x.id === "london" && x.price === price);
  s.trade(o - HOUR, 100, 3); s.trade(o, 100, 3); assert.ok(has(o + SEC, 110, "newHigh", 110)); s.trade(o + 2 * SEC, 95, 3);
  assert.ok(has(after, 111, "brokeHigh", 110)); assert.ok(!has(after + 1, 112, "brokeHigh", 110)); assert.ok(!has(after + 2, 108, "rejectedHigh", 110)); assert.ok(has(after + 3, 107, "rejectedHigh", 110));
  const r = s.table("GC", after + 4).main.find(x => x.id === "london")!; assert.deepEqual([r.high, r.low, r.highState, r.lowState, r.complete], [11, 9.5, "rejected", "none", true]); assert.equal(s.ranges.get("day")!.at(-1)!.complete, false, "data began after the exchange day opened");
});
test("previous day across a weekend but not across a missing day", () => {
  const prev = (a: string, b: string) => { const s = new SessionEngine(); s.trade(t(a), 100, 3); s.trade(t(b), 101, 3); return s.table("GC", t(b)).main.some(x => x.id === "prevday"); };
  assert.ok(prev("2026-12-18T15:00:00Z", "2026-12-21T15:00:00Z")); assert.ok(!prev("2026-12-15T15:00:00Z", "2026-12-17T15:00:00Z"));
});
test("candle timers", () => { const x = t("2026-12-16T15:03:20Z"); assert.deepEqual(FRAMES.map(f => remaining(f[0], x)), [40, 40, 100, 700, 1600, 3400]); assert.equal(remaining(60, t("2026-12-16T15:03:00Z")), 60); assert.equal(remaining(60, x + 1), 40); assert.equal(timerText(3400), "56:40"); });
test("correlation needs enough samples", () => {
  const i = new IntermarketEngine(), g = new SplitMix(1), bars = []; let c = 1000, m = T0 - T0 % MIN; for (let k = 0; k < 100; k++) { c += g.gauss() * 5; const p = rnd(c); bars.push(newBar(m, p)); i.add("X", 5000 - p, m); m += MIN; }
  assert.ok(i.snapshot(bars)[0].correlation! < -0.95); assert.equal(i.snapshot(bars.slice(-30))[0].correlation, undefined);
});
