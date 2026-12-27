import { test } from "node:test";
import assert from "node:assert/strict";
import { parseIso } from "../src/core/time";
import { Backtester } from "../src/core/backtest";
import { Sym, defaultConfig } from "../src/core/types";
import { diff, golden } from "./golden";

const g = golden("backtest"), start = parseIso("2026-09-13T22:00:00Z")!, clean = (x: unknown) => JSON.parse(JSON.stringify(x));
export const sameTrades = (symbol: Sym) => { for (const r of g.runs) if (r.symbol === symbol) test(`same back test trades as the Mac app: ${r.symbol} seed ${r.seed}`, () => {
  const o = new Backtester(r.symbol as Sym, { days: 1, seed: r.seed, start, trends: false }).run(defaultConfig(r.symbol));
  assert.deepEqual(diff(clean({ symbol: r.symbol, seed: r.seed, missed: o.missed, events: o.events, dates: o.dates, trades: o.trades }), r), []);
}); };
export const sameReport = () => test("same back test report as the Mac app", () => {
  const { report } = new Backtester("GC", { days: 4, seed: 7, start, trends: true }).report(defaultConfig("GC"), false), a = clean(report), b = g.report;
  for (const x of [a, b]) { delete x.id; delete x.createdAt; x.config.enabled.sort(); } assert.deepEqual(diff(a, b), []);
});
