import { closeSync, openSync, readSync } from "node:fs";
import { basename } from "node:path";
import { HOUR, MIN, SEC, nowUs } from "./time";
import { DBNConverter, DBNDecoder, DBNRecord } from "./dbn";
import { MarketEngine } from "./engine";
import { CME, FULL_DAY, isTrading, windowOf } from "./sessions";
import { SimMarket } from "./sim";
import { BacktestReport, MIN_SAMPLE, SimTrade, stats } from "./stats";
import { DataKind, EngineConfig, INST, MarketEvent, NewsItem, Scenario, Sym, sign, toPrice } from "./types";

export type DataSet = { files: string[] } | { days: number; seed: number; start: number; trends: boolean };
export interface RunResult { trades: SimTrade[]; dates: string[]; missed: number; rejected: number; events: number; hadBook: boolean }
interface Open { s: Scenario; signalTs: number; entry?: number; entryTs: number; date: string; dayEnd: number }

function readFile(path: string, body: (r: [number, DBNRecord][]) => boolean) {
  const f = openSync(path, "r"), chunk = Buffer.alloc(4 << 20), d = new DBNDecoder();
  try { for (let n; (n = readSync(f, chunk)) > 0;) { const recs: [number, DBNRecord][] = []; d.feed(Buffer.from(chunk.subarray(0, n)), (i, r) => recs.push([i, r])); if (recs.length && !body(recs)) return; } } finally { closeSync(f); }
}

export class Backtester {
  news: NewsItem[] = []; /** Reaction time of a person placing the order by hand. */ entryDelaySec = 3;
  constructor(readonly symbol: Sym, readonly data: DataSet) {}
  get kind(): DataKind { return "files" in this.data ? "historical" : "simulated"; }
  get name() { const d = this.data; return "files" in d ? d.files.map(f => basename(f)).join(", ") : `simulated ${d.days}d seed ${d.seed}${d.trends ? "" : " random walk"}`; }

  /** Feeds events in time order. Files must be passed in chronological order. */
  private stream(body: (e: MarketEvent[]) => void): number {
    const d = this.data;
    if (!("files" in d)) {
      const m = new SimMarket(this.symbol, d.seed, d.trends); body(m.snapshot(d.start));
      for (let s = 1; s <= d.days * 86400; s++) { const ts = d.start + s * SEC; if (isTrading(CME.state(ts))) body(m.step(ts, 1)); }
      return 0;
    }
    let rejected = 0;
    for (const f of d.files) {
      // A file holds one schema. Look at the first records to learn which.
      let hasTrades = false; readFile(f, r => { hasTrades = r.some(x => x[1].r === "trade"); return false; });
      const conv = new DBNConverter(this.symbol, !hasTrades); let inst: number | undefined, bad = false;
      readFile(f, recs => {
        const out: MarketEvent[] = [];
        for (const [id, r] of recs) { const e = conv.convert(r); if (!e) continue; inst ??= id; if (id !== inst) { bad = true; continue; } out.push(e); }
        body(out); return !bad;
      });
      // One contract per file: mixing expiries would create false price jumps.
      if (bad) throw new Error(`الملف ${basename(f)} يحتوي أكثر من عقد. اطلب عقداً واحداً لكل ملف.`);
      rejected += conv.rejected;
    }
    return rejected;
  }

  run(cfg0: EngineConfig, progress?: (d: string) => void): RunResult {
    const res: RunResult = { trades: [], dates: [], missed: 0, rejected: 0, events: 0, hadBook: true }, cfg = { ...cfg0 }, sym = this.symbol, I = INST[sym], news = this.news;
    if ("files" in this.data) { let mbo = false; readFile(this.data.files[0], r => { mbo = r.some(x => x[1].r === "mbo"); return false; }); cfg.requireBook = res.hadBook = mbo; }
    const eng = new MarketEngine(sym, cfg); eng.setSource({ provider: this.name, contract: sym, kind: this.kind, hasMBO: res.hadBook }); eng.news = news; eng.newsConnected = news.length > 0;
    let open: Open | undefined, lastDate = "", lastHour = -1; const slip = cfg.slippageTicks * I.tickSize, delay = this.entryDelaySec * SEC;
    eng.onScenario = s => { if (s.status === "active" && !open) open = { s, signalTs: s.updatedAt, entryTs: 0, date: "", dayEnd: Infinity }; };
    const finish = (o: Open, exit: number, ts: number, outcome: SimTrade["outcome"]) => {
      const entry = o.entry!, netUSD = (exit - entry) * sign(o.s.direction) * I.pointValue - 2 * cfg.commissionPerSide;
      res.trades.push({ strategy: o.s.strategy, direction: o.s.direction, date: o.date, session: o.s.sessionID ?? "other", trending: o.s.trending, nearNews: news.some(n => n.impact === 1 && Math.abs(n.time - o.entryTs) < 30 * MIN),
        entryTs: o.entryTs, exitTs: ts, entry, exit, outcome, r: netUSD / (Math.abs(entry - o.s.invalidation) * I.pointValue), netUSD }); open = undefined;
    };
    res.rejected = this.stream(events => {
      for (const e of events) {
        res.events++;
        // Orders see the trade before the engine does, so a signal can never use the trade that fills it.
        if (e.k === "trade") {
          const h = Math.floor(e.ts / HOUR); if (h !== lastHour) { lastHour = h; const d = CME.tradeDate(e.ts); if (d !== lastDate) { lastDate = d; res.dates.push(d); progress?.(d); } }
          const o = open;
          if (o) {
            const p = toPrice(sym, e.price), d = sign(o.s.direction), s = o.s;
            if (o.entry === undefined) {
              if (e.ts - o.signalTs >= delay) {
                if ((p - s.invalidation) * d <= 0 || e.ts - o.signalTs > cfg.setupExpiryMinutes * MIN) { res.missed++; open = undefined; }
                else if (p >= s.entryLow - I.tickSize / 2 && p <= s.entryHigh + I.tickSize / 2) { o.entry = p + d * slip; o.entryTs = e.ts; o.date = lastDate; o.dayEnd = windowOf(FULL_DAY, e.ts)?.end ?? Infinity; }
              }
            } else if (s.targets.length) {
              const t = s.targets[0].price;
              if ((p - s.invalidation) * d <= 0) finish(o, p - d * slip, e.ts, "stop");
              // A limit at the target counts as filled only after price trades through it.
              else if ((p - t) * d >= I.tickSize * 0.5) finish(o, t, e.ts, "target");
              else if (e.ts - o.entryTs > cfg.maxScenarioMinutes * MIN || e.ts >= o.dayEnd - MIN) finish(o, p - d * slip, e.ts, "time");
            }
          }
        }
        eng.process(e);
      }
    });
    return res;
  }

  /** Chooses thresholds on the first 60% of days, skips one day, reports only on the remaining days. */
  report(base: EngineConfig, calibrate: boolean, progress?: (d: string) => void): { report: BacktestReport; all: SimTrade[] } {
    let best = base, res = this.run(base, progress), did = false; const dates = res.dates, cut = Math.trunc(dates.length * 0.6), calib = new Set(dates.slice(0, cut)), test = new Set(dates.slice(cut + 1)), notes: string[] = [];
    if (calibrate && dates.length >= 10) {
      const score = (t: SimTrade[]) => { const c = t.filter(x => calib.has(x.date)); return c.length >= 30 ? c.reduce((a, x) => a + x.r, 0) / c.length : undefined; };
      let top = score(res.trades);
      for (const g of [3, 4]) for (const pc of [0.52, 0.55, 0.6]) for (const ab of [3, 5]) {
        if (base.minEvidenceGroups === g && base.pressureConfirm === pc && base.absorptionVolumeMultiple === ab) continue;
        const c = { ...base, minEvidenceGroups: g, pressureConfirm: pc, absorptionVolumeMultiple: ab }, r = this.run(c), s = score(r.trades); if (s !== undefined && s > (top ?? -Infinity)) { top = s; best = c; res = r; }
      }
      did = top !== undefined;
      if (did) best = { ...best, calibratedFrom: `${this.name}, ${dates[0]} - ${dates[cut - 1]}` }; else notes.push("عينة المعايرة أقل من 30 صفقة، استُخدمت القيم الافتراضية");
    }
    if (dates.length < 3) notes.push("عدد الأيام لا يسمح بفصل المعايرة عن الاختبار");
    const t = res.trades.filter(x => test.has(x.date));
    if (this.kind === "simulated") notes.push("بيانات محاكاة: النتائج تختبر عمل البرنامج ولا تدل على أداء في السوق");
    if (!res.hadBook) notes.push("ملف صفقات دون عمق سوق: أدلة السيولة غير متاحة");
    if (!this.news.length) notes.push("لم يُقدَّم تقويم أخبار، لذلك لا يُفصل الأداء أثناء الأخبار");
    if (t.length < MIN_SAMPLE) notes.push(`عينة الاختبار ${t.length} صفقة، والحد الأدنى ${MIN_SAMPLE}`);
    const group = (k: (t: SimTrade) => string) => { const m = new Map<string, SimTrade[]>(); for (const x of t) { const i = k(x), l = m.get(i); if (l) l.push(x); else m.set(i, [x]); } return [...m].map(([i, l]) => stats(i, l)).sort((a, b) => a.id < b.id ? -1 : 1); };
    const createdAt = nowUs();
    return { all: res.trades, report: { id: `${this.symbol}-${Math.floor(createdAt / SEC)}`, symbol: this.symbol, dataset: this.name, kind: this.kind, createdAt, firstDate: dates[0] ?? "", lastDate: dates.at(-1) ?? "", calibrationDays: calib.size, embargoDays: dates.length > cut ? 1 : 0, testDays: test.size,
      config: best, calibrated: did, hadBook: res.hadBook, trades: t.length, missedEntries: res.missed, rejectedPrices: res.rejected, overall: stats("all", t), byStrategy: group(x => x.strategy), bySession: group(x => x.session), byRegime: group(x => x.trending ? "trend" : "range"), byNews: this.news.length ? group(x => x.nearNews ? "news" : "quiet") : [], notes } };
  }
}
