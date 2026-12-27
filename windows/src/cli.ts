import { createWriteStream, readFileSync, renameSync, rmSync } from "node:fs";
import { basename } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { Backtester, DataSet } from "./core/backtest";
import { MarketEngine } from "./core/engine";
import { SimMarket } from "./core/sim";
import { Fmt, SEC, parseIso } from "./core/time";
import { MarketEvent, NewsItem, Sym, defaultConfig } from "./core/types";
import { http } from "./services/http";
import { redact } from "./services/redact";
import { saveReport } from "./services/reports";
import { Secrets } from "./services/secrets";
import { defaultSettings } from "./services/settings";

const args = process.argv.slice(2), has = (n: string) => args.includes(`--${n}`);
const opt = (n: string): string | undefined => { const i = args.indexOf(`--${n}`); return i < 0 ? undefined : args[i + 1]; };
const files = (n: string): string[] => { const i = args.indexOf(`--${n}`); if (i < 0) return []; const r = args.slice(i + 1), e = r.findIndex(x => x.startsWith("--")); return e < 0 ? r : r.slice(0, e); };
function die(m: string): never { console.error(m); process.exit(1); }
function num(n: string, d: number): number; function num(n: string): number | undefined;
function num(n: string, d?: number) { const s = opt(n); if (s === undefined) return d; const v = Number(s); return s.trim() && Number.isFinite(v) ? v : die(`--${n}: not a number`); }
const usage = `futures-cli backtest --symbol GC|NQ (--files a.dbn b.dbn … | --sim DAYS [--seed N] [--random-walk]) [--calibrate] [--news calendar.csv] [--commission 2.5] [--slippage 1]
futures-cli bench [--symbol GC|NQ] [--seconds 3600]
futures-cli cost  --symbol GC --contract GCG7 --schema mbo --start 2026-12-01 --end 2026-12-20    (asks Databento for a price; downloads nothing)
futures-cli fetch (same options) --max-usd 5 --out file.dbn    (downloads only if the quoted price is not above --max-usd)`;
const symbol = (): Sym => { const s = (opt("symbol") ?? "GC").toUpperCase(); return s === "GC" || s === "NQ" ? s : die("--symbol GC or NQ"); };
/** Lines of "2026-12-04T13:30:00Z,Title". Other lines are skipped. */
const calendar = (path: string): NewsItem[] => readFileSync(path, "utf8").split(/\r?\n/).flatMap((l, i) => {
  const c = l.indexOf(","), t = c > 0 ? parseIso(l.slice(0, c)) : undefined; return t === undefined ? [] : [{ id: String(i), title: l.slice(c + 1), country: "US", time: t, impact: 1, source: basename(path), isCalendar: true }];
});
function databento(path: string, q: Record<string, string>) {
  const k = Secrets.get("databento") ?? die("No Databento key in Windows Credential Manager. Add it in the app settings.");
  return http(`https://hist.databento.com/v0/${path}?${new URLSearchParams(q)}`, { headers: { Authorization: `Basic ${Buffer.from(`${k}:`).toString("base64")}` } });
}
function query(): Record<string, string> { const c = opt("contract"), start = opt("start"), end = opt("end"); return c && start && end ? { dataset: "GLBX.MDP3", symbols: c, stype_in: "raw_symbol", schema: opt("schema") ?? "mbo", start, end } : die(usage); }
async function cost(): Promise<number> {
  const r = await databento("metadata.get_cost", { ...query(), mode: "historical-streaming" }), t = (await r.text()).trim(), v = Number(t);
  if (r.status !== 200 || !t || !Number.isFinite(v)) die(`Databento: ${redact(t.slice(0, 400))}`); console.log(`Databento quote: $${Fmt.number(v, 4)}`); return v;
}
function backtest() {
  const s = symbol(), f = files("files"), days = num("sim"); if (!f.length && !(days && days > 0)) die(usage);
  const data: DataSet = f.length ? { files: f } : { days: Math.floor(days!), seed: num("seed", 7), start: parseIso("2026-09-13T22:00:00Z")!, trends: !has("random-walk") };
  const c = defaultConfig(s), b = new Backtester(s, data), n = opt("news"); c.commissionPerSide = num("commission", c.commissionPerSide); c.slippageTicks = Math.trunc(num("slippage", c.slippageTicks)); if (n) b.news = calendar(n);
  const { report: r, all } = b.report(c, has("calibrate"), d => console.log("·", d)), path = saveReport(r), sum = all.reduce((a, x) => a + x.r, 0);
  console.log(`${s} ${r.kind} ${r.firstDate}…${r.lastDate}  calibration ${r.calibrationDays}d  embargo ${r.embargoDays}d  test ${r.testDays}d`);
  console.log(`all days meanR ${Fmt.number(all.length ? sum / all.length : 0, 3)} sum ${Fmt.number(sum, 2)}`);
  console.log(`scenarios filled (all days): ${all.length}  test: ${r.trades}  missed: ${r.missedEntries}  off-tick prices rejected: ${r.rejectedPrices}`);
  for (const x of [r.overall, ...r.byStrategy, ...r.bySession, ...r.byRegime, ...r.byNews])
    console.log(x.id.padEnd(24), `n=${x.n}`, `target-first=${x.targetFirst}`, `meanR=${x.meanR === undefined ? "-" : Fmt.number(x.meanR, 3)}`, `median min=${x.medianMinutes === undefined ? "-" : Fmt.number(x.medianMinutes, 1)}`, x.sufficient ? "" : "(sample too small)");
  for (const x of r.notes) console.log("!", x); console.log("saved:", path);
}
function bench() {
  const s = symbol(), secs = num("seconds", 3600), m = new SimMarket(s, 1), t0 = 1_789_336_800 * SEC, all: MarketEvent[] = m.snapshot(t0); for (let i = 1; i <= secs * 10; i++) for (const e of m.step(t0 + i * SEC / 10, 0.1)) all.push(e);
  const e = new MarketEngine(s); e.setSource({ provider: "bench", contract: "SIM", kind: "simulated", hasMBO: true });
  const a = performance.now(); for (const x of all) e.process(x); const el = (performance.now() - a) / 1000, snap: number[] = [];
  for (let i = 0; i < 200; i++) { const x = performance.now(); e.snapshot(); snap.push(performance.now() - x); } snap.sort((x, y) => x - y);
  console.log(`events ${all.length}  time ${Fmt.number(el, 2)} s  rate ${Fmt.number(all.length / el, 0)}/s  snapshot p50 ${Fmt.number(snap[100], 2)} ms p99 ${Fmt.number(snap[198], 2)} ms`);
}
async function fetchFile() {
  const max = num("max-usd"), out = opt("out"); if (max === undefined || !out) die(usage);
  if (await cost() > max) die(`Above --max-usd ${max}. Nothing downloaded.`);
  const r = await databento("timeseries.get_range", { ...query(), encoding: "dbn", compression: "none" }); if (r.status !== 200 || !r.body) die(`Databento returned ${r.status}`);
  // A download that breaks off must not look like a finished file.
  const part = `${out}.part`; try { await pipeline(Readable.fromWeb(r.body as any), createWriteStream(part)); renameSync(part, out); } catch (e) { rmSync(part, { force: true }); throw e; } console.log("saved:", out);
}
const commands: Record<string, () => unknown> = { backtest, bench, cost, fetch: fetchFile, "default-settings": () => console.log(JSON.stringify(defaultSettings())) };
try { await (commands[args[0]] ?? (() => console.log(usage)))(); } catch (e) { die(redact((e as Error).message)); }
