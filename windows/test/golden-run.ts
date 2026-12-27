import { test } from "node:test";
import assert from "node:assert/strict";
import { HOUR, SEC, parseIso } from "../src/core/time";
import { MarketEngine } from "../src/core/engine";
import { SimMarket } from "../src/core/sim";
import { MarketEvent } from "../src/core/types";
import { diff, golden } from "./golden";

function mix(e: MarketEvent, x: number): number {
  const m = (v: number) => { x = Math.imul(x ^ v, 16777619) >>> 0; };
  m(Math.floor(e.ts / 1000) % 2 ** 32); m(e.last ? 1 : 0); m(e.snap ? 1 : 0);
  if (e.k === "trade") { m(1); m(e.price); m(e.size); m(e.agg === "buy" ? 1 : e.agg === "sell" ? 2 : 3); }
  else if (e.k === "order") { m(2); m(e.act === "A" ? 1 : e.act === "M" ? 2 : 3); m(e.id as number); m(e.side === "B" ? 1 : 2); m(e.price); m(e.size); }
  else if (e.k === "fill") { m(3); m(e.id as number); m(e.price); m(e.size); } else m(e.k === "clear" ? 4 : e.k === "beat" ? 5 : 6);
  return x;
}
export const sameAsMac = (name: string) => test(`same events, scenarios, alerts, logs and snapshots as the Mac engine: ${name}`, () => {
  const g = golden(name), t0 = parseIso(g.start)!, e = new MarketEngine(g.symbol), m = new SimMarket(g.symbol, g.seed); e.setSource({ provider: "golden", contract: "SIM", kind: "simulated", hasMBO: g.mbo });
  const scenarios: unknown[] = [], alerts: any[] = [], logs: string[] = [], hashes: number[] = [], snaps: unknown[] = []; let h = 2166136261;
  e.onScenario = s => scenarios.push(structuredClone(s)); e.onAlert = a => alerts.push(a); e.onLog = s => logs.push(s);
  if (g.news) { e.newsConnected = true; e.news = [{ id: "n", title: "CPI", country: "US", time: t0 + 4 * HOUR, impact: 1, source: "t", isCalendar: true }]; }
  const feed = (ev: MarketEvent[]) => { for (const x of ev) h = mix(x, h); e.processAll(ev); };
  feed(m.snapshot(t0));
  for (let i = 1; i <= g.hours * 3600; i++) { feed(m.step(t0 + i * SEC, 1)); if (i % 3600 === 0) hashes.push(h); if (i % 1800 === 95) snaps.push(JSON.parse(JSON.stringify(e.snapshot()))); }
  assert.deepEqual(hashes, g.hashes, "event stream");
  assert.deepEqual(diff(JSON.parse(JSON.stringify(scenarios)), g.scenarios), [], "scenarios");
  assert.deepEqual(alerts.map(a => [a.kind, a.key, a.title, a.body, a.ts]), g.alerts.map((a: any[]) => [a[0], a[1].replace(/\.0$/, ""), a[2], a[3], Math.round(a[4] / 1000)]), "alerts");
  assert.deepEqual(logs, g.logs, "logs"); assert.deepEqual(diff(snaps, g.snapshots), [], "snapshots");
});
