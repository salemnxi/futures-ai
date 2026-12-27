// Draws every screen to PNG files with simulated data, the same set as the Mac version: npm run render -- <folder>
import { BrowserWindow, app, ipcMain } from "electron";
import { mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { MarketEngine } from "../src/core/engine";
import { SimMarket } from "../src/core/sim";
import { DAY, HOUR, SEC, nowUs } from "../src/core/time";
import { EntryZones, MarketSnapshot } from "../src/core/types";
import type { AppState, WindowName } from "../src/app/ipc";
import { Hub, Output } from "../src/services/hub";
import { defaultSettings } from "../src/services/settings";
import { saveReport } from "../src/services/reports";
import { Backtester } from "../src/core/backtest";
import { defaultConfig } from "../src/core/types";

const dir = resolve(process.argv.at(-1)!), dist = resolve("dist"), pause = (ms: number) => new Promise(r => setTimeout(r, ms));
const state: AppState = { symbol: "GC", pressureWindow: 5, settings: defaultSettings(), simulating: false, keys: { databento: true } };
let out: Output | undefined; const hub = new Hub({ ...state.settings, source: "none" }, () => undefined), report = new Backtester("GC", { days: 2, seed: 7, start: Date.UTC(2026, 8, 13, 22) * 1000, trends: true });
const windows: Partial<Record<WindowName, BrowserWindow>> = {};
async function shot(w: WindowName, name: string, width: number, height: number, click: string[] = []) {
  let b = windows[w]; if (!b) { b = windows[w] = new BrowserWindow({ width, height, useContentSize: true, webPreferences: { preload: join(dist, "preload.cjs"), sandbox: true } }); b.webContents.on("console-message", e => console.log(w, e.message)); await b.loadFile(join(dist, "index.html"), { query: { w } }); }
  b.setContentSize(width, height); b.webContents.send("state", state); b.webContents.send("output", out); await pause(150);
  for (const c of click) { await b.webContents.executeJavaScript(`document.querySelector(${JSON.stringify(c)}).click()`); await pause(150); } await pause(450);
  writeFileSync(join(dir, `${name}.png`), (await b.webContents.capturePage()).toPNG()); console.log(name);
}
const SRC = { provider: "محاكاة داخلية", contract: "GC-SIM", kind: "simulated", hasMBO: true } as const;
/** First moment in a simulated run that `want` accepts. */
function find(hours: number, t0: number, every: number, want: (e: MarketEngine) => MarketSnapshot | false): MarketSnapshot | undefined {
  const e = new MarketEngine("GC"), m = new SimMarket("GC", 11); e.setSource(SRC); for (const x of m.snapshot(t0)) e.process(x);
  for (let i = 1; i < hours * 3600; i++) { for (const x of m.step(t0 + i * SEC, 1)) e.process(x); if (i % every === 0) { const s = want(e); if (s) return s; } } return undefined;
}
void app.whenReady().then(async () => {
  mkdirSync(dir, { recursive: true }); ipcMain.on("command", () => undefined);
  ipcMain.handle("request", (_e, k: string) => k === "log" ? { rows: hub.store?.logs(80) ?? [], scenarios: hub.store?.scenarios(30) ?? [] } : k === "reports" ? [saved] : undefined);
  const saved = report.report(defaultConfig("GC"), false).report; saveReport(saved);
  await shot("main", "main-start", 1080, 900); hub.onOutput = o => { out = o; }; hub.start(); await pause(2500);
  state.settings.source = "none"; await shot("main", "main-nosource", 1080, 900);
  state.settings.source = "free"; hub.apply(state.settings); await pause(2500); await shot("main", "main-free-offline", 1080, 900);
  const now = nowUs(); out = { ...out!, free: { GC: { symbol: "GC", price: 1000.25, changePct: 0.42, instrument: "أونصة الذهب الفورية XAU/USD", source: "gold-api.com", sourceTime: now, received: now } }, freeErrors: { NQ: "Twelve Data: المفتاح غير صالح" }, freeLevels: { GC: { symbol: "GC", high: 1010.5, low: 990.25, close: 998, day: "2026-12-25", source: "gold-api.com" } } };
  hub.onOutput = undefined; await shot("main", "main-free", 1080, 900); state.symbol = "NQ"; await shot("main", "main-free-nq", 1080, 900); state.symbol = "GC";
  state.simulating = true; hub.onOutput = o => { out = o; }; hub.apply({ ...state.settings, source: "demo" }); for (let i = 0; i < 100 && !out?.markets.GC.quality.ok; i++) await pause(200); await pause(3000);
  await shot("main", "main-gc", 1080, 1010); state.symbol = "NQ"; await shot("main", "main-nq", 1080, 1010); state.symbol = "GC"; hub.onOutput = undefined; const live = out!;
  const s = find(12, nowUs() - 12 * HOUR, 1, e => e.scenario?.status === "active" && e.snapshot()), z = find(20, nowUs() - DAY * 4, 60, e => { const x = e.snapshot(); return x.zones.buy !== undefined && x.zones.sell !== undefined && x; });
  const put = (gc: Partial<MarketSnapshot>) => { out = { ...live, markets: { ...live.markets, GC: { ...live.markets.GC, ...gc, quality: { ...live.markets.GC.quality, lastRecv: nowUs(), ...gc.quality } } } }; };
  if (s) { put({ scenario: s.scenario, zones: s.zones, price: s.price, sellLiquidity: s.sellLiquidity, buyLiquidity: s.buyLiquidity, quality: undefined }); await shot("main", "main-scenario", 1080, 1010); await shot("details", "details-evidence", 940, 680, ['[data-v="evidence"]']); }
  const zones: EntryZones = z?.zones ?? live.markets.GC.zones; put({ zones, scenario: undefined }); await shot("main", "main-zones", 1080, 1010); await shot("main", "main-narrow", 964, 620);
  const why = "انقطعت البيانات منذ 21 ثانية"; put({ zones: { blocked: why }, scenario: undefined, quality: { ...live.markets.GC.quality, ok: false, reasons: [why] } }); await shot("main", "main-stopped", 1080, 1010); out = live;
  for (const t of ["flow", "sessions", "related", "source", "tests", "log"]) await shot("details", `details-${t}`, 940, 680, [`[data-v="${t}"]`]);
  for (let i = 0; i < 6; i++) await shot("settings", `settings-${i}`, 684, 600, [`[data-act="settingsTab"][data-v="${i}"]`]);
  hub.stop(); app.exit(0);
});
