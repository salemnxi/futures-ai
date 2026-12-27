import { Fmt, HOUR, MIN, SEC, rnd } from "./time";
import { Bar, BarSeries, Swing, TA, volume } from "./bars";
import { AbsorptionEngine, Area, IcebergEngine, LiquidityEngine, OrderBook, PressureEngine, VolumeProfileEngine, maxKey, minKey } from "./flow";
import { LevelWatcher, RefLevel, stacked } from "./levels";
import { CME, DEFAULT_SESSIONS, SessionDef, SessionEngine, SessionEvent, fastDayStart, FULL_DAY, windowOf } from "./sessions";
import { MODELS, StrategyContext, buildZone, groupsMet, requiredMet, supervise, zoneHolds } from "./strategies";
import {
  AlertEvent, AlertKind, Aggressor, BookPressure, ContextSnapshot, DataQuality, Direction, EngineConfig, EntryZone, EntryZones, FlowMark, FlowSnapshot, INST, LiquidityLevel, MarketEvent, MarketSnapshot, NewsItem,
  PressureWindow, ProfileSnapshot, ProvenanceItem, RelatedMarket, STRATEGIES, Scenario, ScenarioStatus, SessionRange, Side, SourceInfo, Sym, buyShare, defaultConfig, dirAr, kindAr, sign, statusAr, strategyAr, text, toPrice, toTicks,
  windowComplete, zoneReason,
} from "./types";

const pct = (v: number) => rnd(v * 100);

/** All analysis for one instrument. Deterministic: the same events give the same output live, in replay and in back tests.
 *  A line by line port of the Mac engine (Sources/SFCore/Engines); test/golden holds that engine's own output for comparison. */
export class MarketEngine {
  cfg: EngineConfig; source?: SourceInfo; news: NewsItem[] = []; newsConnected = false; intermarket: RelatedMarket[] = [];
  onScenario?: (s: Scenario) => void; onAlert?: (a: AlertEvent) => void; onLog?: (m: string) => void;
  readonly book = new OrderBook(); readonly pressure = new PressureEngine(); readonly profile = new VolumeProfileEngine(); readonly sessions: SessionEngine;
  private absorption = new AbsorptionEngine(); private iceberg = new IcebergEngine(); private liquidity = new LiquidityEngine(); private watcher = new LevelWatcher();
  readonly b1 = new BarSeries(60, true); readonly b5 = new BarSeries(300); readonly b15 = new BarSeries(900); readonly b60 = new BarSeries(3600); private series = [this.b1, this.b5, this.b15, this.b60];
  now = 0; lastTrade?: { ts: number; price: number }; lastEventTs = 0; lastRecv = 0; scenario?: Scenario;
  private firstTradeTs?: number; private cvd = 0; private settlement?: number; private backfilling = false; private bookGap?: string; private crossedSince?: number; private lastSec = 0;
  private lagWindow: { sec: number; lag: number }[] = []; private lastLag?: number; private dayStart = 0;
  private marks: FlowSnapshot = { delta1m: 0, cvd: 0, stackedBuy: [], stackedSell: [], absorptions: [], icebergs: [], sweeps: [], divergences: [], topExecuted: [] };
  private opening?: { start: number; end: number; high: number; low: number }; private openingCheck = 0;
  private bookShares: { sec: number; share: number }[] = []; private bookNow?: { bid: number; ask: number; ticks: number };
  private scenarioClosedAt?: number; private zones: Partial<Record<Direction, EntryZone>> = {}; private zoneEnded: Partial<Record<Direction, number>> = {};
  private pressureSide = 0; private area?: Area; private recentCloses = new Map<string, number>(); private atr1?: number; private atr5?: number; private medianLevelVolume?: number;
  private readonly inst; private readonly px: (t: number) => number; private readonly tx: (p: number) => string;

  constructor(readonly symbol: Sym, config?: EngineConfig, sessions: SessionDef[] = DEFAULT_SESSIONS) {
    this.cfg = config ?? defaultConfig(symbol); this.sessions = new SessionEngine(sessions); this.inst = INST[symbol]; this.px = t => toPrice(symbol, t); this.tx = p => text(symbol, p);
  }
  /** A new contract makes old prices incomparable, so the caller must create a new engine for it. */
  setSource(s: SourceInfo) { this.source = s; }

  // MARK: events
  processAll(e: MarketEvent[]) { for (const x of e) this.process(x); }
  process(e: MarketEvent) {
    if (e.recv > this.lastRecv) this.lastRecv = e.recv;
    switch (e.k) {
      case "trade":
        if (e.size <= 0) return;
        this.advance(e.ts); this.lastEventTs = Math.max(this.lastEventTs, e.ts); this.trade(Math.max(e.ts, this.now), e.price, e.size, e.agg); this.noteLag(e); break;
      case "order": if (e.act === "C") this.iceberg.remove(e.id); this.book.apply(e.act, e.id, e.side, e.price, e.size); this.bookEvent(e); break;
      case "fill": {
        const h = this.iceberg.fill(e.id, e.size, this.book.orders.get(e.id));
        if (h) this.add(this.marks.icebergs, { price: this.px(e.price), size: h.executed, direction: h.side === "B" ? "long" : "short", ts: e.ts, estimated: false, note: `نُفّذ ${h.executed} مقابل ${h.shown} ظاهر لنفس الأمر` });
        break;
      }
      case "level": this.book.set(e.side, e.price, e.size); this.bookEvent(e); break;
      case "clear": this.book.clear(); this.iceberg.clear(); this.liquidity.clear(); break;
      case "settlement": this.settlement = e.price; break;
      case "gap": this.bookGap = e.why; this.sessions.markGap(Math.max(this.now, e.ts)); this.onLog?.(`${this.symbol}: فقد بيانات: ${e.why}`); break;
      case "backfill": this.backfilling = e.on; break;
      case "beat": this.advance(e.ts); break;
    }
    if (e.snap && e.last && !this.book.isEmpty) this.bookGap = undefined;
  }
  private bookEvent(e: MarketEvent) {
    if (e.snap || this.backfilling) return;
    this.lastEventTs = Math.max(this.lastEventTs, e.ts); this.advance(e.ts);
    if (e.last) { if (this.book.isCrossed) this.crossedSince ??= e.ts; else this.crossedSince = undefined; this.noteLag(e); }
  }
  private noteLag(e: MarketEvent) {
    const lag = e.recv - e.ts, sec = Math.floor(e.recv / SEC), l = this.lagWindow.at(-1); this.lastLag = lag;
    if (l?.sec === sec) l.lag = Math.min(l.lag, lag); else { this.lagWindow.push({ sec, lag }); if (this.lagWindow.length > 60) this.lagWindow.shift(); }
  }
  /** Smallest receive lag of the last minute: clock difference plus minimum transport time. */
  get clockOffset() { if (!this.lagWindow.length) return 0; const m = Math.min(...this.lagWindow.map(x => x.lag)); return Math.abs(m) < 60 * SEC && m !== 0 ? -m : 0; }

  private advance(ts: number) {
    if (ts <= this.now) return;
    this.now = ts; const sec = Math.floor(ts / SEC); if (sec <= this.lastSec) return;
    this.lastSec = sec; const start = sec * SEC;
    this.b5.advance(start); this.b15.advance(start); this.b60.advance(start); const minute = this.b1.advance(start);
    this.everySecond(); if (minute) this.everyMinute();
  }
  private trade(ts: number, p: number, size: number, agg: Aggressor) {
    this.firstTradeTs ??= ts;
    const w = fastDayStart(ts, this.dayStart); if (w !== undefined && w !== this.dayStart) { this.dayStart = w; this.profile.reset(); this.area = undefined; }
    this.cvd += agg === "buy" ? size : agg === "sell" ? -size : 0; this.lastTrade = { ts, price: p };
    this.pressure.add(ts, size, agg); this.profile.add(p, size); for (const s of this.series) s.add(ts, p, size, agg, this.cvd);
    this.absorption.add(ts, p, size, agg); this.liquidity.trade(ts, p, size);
    this.watcher.trade(ts, p, this.cfg.sweepReturnSec, Math.max(4, Math.trunc(1.5 * (this.atr5 ?? 20)))); this.updateOpening(ts, p);
    if (!this.source?.hasMBO && agg !== "unknown") {
      const side: Side = agg === "buy" ? "A" : "B", shown = this.book.level(side, p)?.size, h = shown === undefined ? undefined : this.iceberg.levelTrade(ts, p, size, shown);
      if (h) this.add(this.marks.icebergs, { price: this.px(p), size: h.executed, direction: side === "B" ? "long" : "short", ts, estimated: true, note: `تقدير: نُفّذ ${h.executed} مقابل أقصى ظاهر ${h.shown}` });
    }
    for (const e of this.sessions.trade(ts, p, Math.max(3, Math.trunc(0.25 * (this.atr5 ?? 12))))) this.sessionAlert(e, ts);
    this.trackScenario(ts, p); this.trackZones(ts, p);
  }
  private add(a: FlowMark[], m: FlowMark) { a.push(m); if (a.length > 20) a.shift(); }
  private updateOpening(ts: number, p: number) {
    const o = this.opening;
    if (o && ts < o.start + 20 * HOUR) { if (ts >= o.start && ts < o.end) { o.high = Math.max(o.high, p); o.low = Math.min(o.low, p); } return; }
    // Outside the opening window: look again once a minute, not on every trade.
    if (ts < this.openingCheck) return;
    this.openingCheck = ts - ts % MIN + MIN; const st = this.inst.openingRangeStartNY, w = windowOf({ id: "or", nameAr: "", tz: "America/New_York", startMin: st, endMin: st + 360 }, ts);
    if (!w) return;
    // Joined after the range began: it cannot be known, so it stays empty.
    const end = w.start + this.cfg.openingRangeMinutes * MIN, known = (this.firstTradeTs ?? ts) <= w.start && ts < end;
    this.opening = { start: w.start, end, high: known ? p : -Infinity, low: known ? p : Infinity };
  }

  // MARK: periodic work
  private everySecond() {
    if (this.backfilling) return;
    if (!this.book.isEmpty) this.liquidity.sample(this.book, this.now);
    this.sampleBook();
    for (const a of this.absorption.detect(this.now, this.cfg.absorptionWindowSec, this.cfg.absorptionVolumeMultiple, this.medianLevelVolume))
      this.add(this.marks.absorptions, { price: this.px(a.price), size: a.size, direction: a.dir, ts: this.now, estimated: true, note: a.dir === "long" ? "بيع عدواني لم يدفع السعر أسفل المستوى" : "شراء عدواني لم يدفع السعر أعلى المستوى" });
    this.checkPressureShift(); this.checkLiquidityNear();
    const s = this.scenario; if (s && (s.status === "waiting" || s.status === "incomplete" || s.status === "active") && !this.quality(this.now).ok) this.close(s, "cancelled", "توقفت البيانات أو نقصت");
  }
  /** Counts both sides over the same distance: twice the 5 minute ATR, or less when one side of the received depth is shorter. */
  private sampleBook() {
    this.bookNow = undefined; const k = this.book, b = k.bestBid, a = k.bestAsk;
    if (this.bookGap !== undefined || b === undefined || a === undefined || a <= b || this.atr5 === undefined) { this.bookShares = []; return; }
    const n = Math.min(Math.max(4, Math.trunc(2 * this.atr5)), b - minKey(k.bids)! + 1, maxKey(k.asks)! - a + 1); let bs = 0, sz = 0;
    for (let i = 0; i < n; i++) { bs += k.bids.get(b - i)?.size ?? 0; sz += k.asks.get(a + i)?.size ?? 0; }
    if (bs + sz <= 0) return;
    this.bookNow = { bid: bs, ask: sz, ticks: n }; this.bookShares.push({ sec: Math.floor(this.now / SEC), share: bs / (bs + sz) });
    if (this.bookShares.length > 90) this.bookShares.splice(0, this.bookShares.length - 75);
  }
  private bookPressure(): BookPressure | undefined {
    const x = this.bookNow; if (!x) return undefined;
    const s = Math.floor(this.now / SEC), avg = (a: number, b: number) => { const v = this.bookShares.filter(q => q.sec >= a && q.sec <= b); return v.length ? v.reduce((t, q) => t + q.share, 0) / v.length : undefined; };
    const cur = avg(s - 9, s); return cur === undefined ? undefined : { bid: x.bid, ask: x.ask, range: this.px(x.ticks), buyShare: cur, before: avg(s - 69, s - 60) };
  }
  private everyMinute() {
    this.atr5 = TA.atr(this.b5.closed); this.atr1 = TA.atr(this.b1.closed); this.area = this.profile.valueArea();
    const v = this.b1.closed.slice(-30).filter(b => b.footprint.size).map(b => volume(b) / b.footprint.size).sort((a, b) => a - b);
    this.medianLevelVolume = v.length >= 15 ? v[v.length >> 1] : undefined;
    this.updateLevels();
    const b = this.b1.closed.at(-1);
    if (b) {
      this.watcher.close(b, b.start + MIN, this.cfg.failedBreakoutMinutes); this.marks.delta1m = b.buy - b.sell;
      const st = stacked(b, this.cfg.stackedImbalanceRatio, this.cfg.stackedImbalanceCount, Math.max(5, Math.trunc(this.medianLevelVolume ?? 5))); this.marks.stackedBuy = st.buy.map(this.px); this.marks.stackedSell = st.sell.map(this.px);
    }
    this.marks.sweeps = this.watcher.sweeps.slice(-8).map(h => ({ price: this.px(h.extreme), size: 0, direction: h.dir, ts: h.ts, estimated: false, note: `سحب خلف ${h.level.name}` }));
    this.divergence();
    if (!this.backfilling) { this.evaluate(); this.updateZones(); }
  }
  private divergence() {
    const s = TA.swings(this.b5.closed, 48), [a, b] = s.filter(x => x.isHigh).slice(-2), [c, d] = s.filter(x => !x.isHigh).slice(-2);
    const push = (x: Swing, direction: Direction, note: string) => { if (!this.marks.divergences.some(m => m.ts === x.ts && m.direction === direction)) this.add(this.marks.divergences, { price: this.px(x.price), size: 0, direction, ts: x.ts, estimated: false, note }); };
    if (b && b.price > a.price && b.cvd < a.cvd) push(b, "short", "قمة أعلى مع دلتا تراكمية أقل");
    if (d && d.price < c.price && d.cvd > c.cvd) push(d, "long", "قاع أدنى مع دلتا تراكمية أعلى");
  }
  private updateLevels() {
    const out: RefLevel[] = [], now = this.now;
    for (const d of this.sessions.defs) {
      const r = this.sessions.finished(d.id, now); if (!r?.complete || CME.tradingHours(r.end, now) >= 26) continue;
      const n = d.id === "day" ? "اليوم السابق" : `جلسة ${d.nameAr}`; out.push({ id: `s:${d.id}:h`, name: `قمة ${n}`, price: r.high, kind: 1 }, { id: `s:${d.id}:l`, name: `قاع ${n}`, price: r.low, kind: -1 });
    }
    const w = this.sessions.finished("week", now); if (w?.complete) out.push({ id: "s:week:h", name: "قمة الأسبوع السابق", price: w.high, kind: 1 }, { id: "s:week:l", name: "قاع الأسبوع السابق", price: w.low, kind: -1 });
    const sw = TA.swings(this.b15.closed, 60), h = sw.findLast(x => x.isHigh), l = sw.findLast(x => !x.isHigh);
    if (h) out.push({ id: "sw:h", name: "قمة 15 دقيقة", price: h.price, kind: 1 }); if (l) out.push({ id: "sw:l", name: "قاع 15 دقيقة", price: l.price, kind: -1 });
    this.watcher.set(out);
  }

  // MARK: quality
  quality(t: number, wallClock?: number): DataQuality {
    const r: string[] = [], recvNow = wallClock ?? this.lastRecv, live = this.source?.kind === "live", since = recvNow - this.lastRecv, c = this.cfg;
    if (!this.source || this.lastRecv === 0) r.push("لا توجد بيانات"); else if (since / SEC > c.staleAfterSec) r.push(`انقطعت البيانات منذ ${Math.floor(since / SEC)} ثانية`);
    if (this.source?.kind === "delayed") r.push("بيانات متأخرة");
    if (this.backfilling) r.push("جارٍ تحميل بيانات اليوم"); else if (live && this.lastLag !== undefined && this.lastLag / SEC > c.maxLatencySec) r.push(`تأخر البيانات ${Math.floor(this.lastLag / SEC)} ثانية`);
    if (c.requireBook && this.lastRecv > 0) {
      if (this.book.isEmpty) r.push("عمق السوق غير متاح");
      if (this.bookGap !== undefined) r.push(`دفتر الأوامر ناقص: ${this.bookGap}`);
      if (this.crossedSince !== undefined && t - this.crossedSince > 2 * SEC) r.push("دفتر الأوامر غير متسق");
    }
    if (this.firstTradeTs !== undefined) { const m = Math.trunc((t - this.firstTradeTs) / MIN); if (m < c.minHistoryMinutes) r.push(`السجل ${m} من ${c.minHistoryMinutes} دقيقة`); } else if (this.lastRecv > 0) r.push("لا توجد صفقات بعد");
    return { ok: !r.length, reasons: r, latencyMs: live && this.lastLag !== undefined ? this.lastLag / 1000 : undefined, lastEvent: this.lastEventTs, lastRecv: this.lastRecv };
  }

  // MARK: scenarios
  private newsBlock(t: number) { return this.news.find(n => n.isCalendar && n.impact === 1 && t >= n.time - Math.trunc(this.cfg.newsBlockBeforeMin * 60) * SEC && t <= n.time + Math.trunc(this.cfg.newsBlockAfterMin * 60) * SEC); }
  private get separation() { return Math.max(2, rnd(0.1 * (this.atr5 ?? 20))); }
  private nearClose() { const d = this.sessions.running("day", this.now); return !!d && d.end - this.now < 15 * MIN; }
  private liq(side: Side, ref: number) { return this.liquidity.strongest(this.book, side, this.symbol, ref, this.now, this.separation); }
  context(): StrategyContext | undefined {
    const p = this.lastTrade?.price, a1 = this.atr1, a5 = this.atr5; if (p === undefined || !a1 || !a5) return undefined;
    const ref = this.px(p), has = !this.book.isEmpty, o = this.opening;
    return { symbol: this.symbol, cfg: this.cfg, now: this.now, price: p, bars1: this.b1.closed.slice(-120), bars5: this.b5.closed.slice(-100), atr1: a1, atr5: a5, trend15: TA.trend(this.b15.closed), trend60: TA.trend(this.b60.closed), efficiency: TA.efficiency(this.b5.closed),
      vwap: this.profile.vwap, profile: this.area, levels: this.watcher.levels, p1: this.pressure.window(1, this.now), p5: this.pressure.window(5, this.now), sellLiq: has ? this.liq("A", ref) : [], buyLiq: has ? this.liq("B", ref) : [],
      absorptions: this.marks.absorptions, icebergs: this.marks.icebergs, divergences: this.marks.divergences, sweeps: this.watcher.sweeps, failed: this.watcher.failed, opening: o && o.high !== -Infinity ? { high: o.high, low: o.low, end: o.end } : undefined };
  }
  private evaluate() {
    const now = this.now; if (this.scenario?.status === "active" || !this.quality(now).ok || this.newsBlock(now)) return;
    const c = this.context(); if (!c || this.nearClose()) return; // a trade needs at least ten minutes
    let best: Scenario | undefined, bestRank = -1;
    for (const id of STRATEGIES) {
      if (!this.cfg.enabled.includes(id)) continue;
      // One shot per idea: the same model waits before it can fire again.
      const t = this.recentCloses.get(id); if (t !== undefined && now - t < 15 * MIN) continue;
      const cand = MODELS[id](c); if (!cand) continue;
      const s = supervise(cand, c); if (typeof s === "string") { if (requiredMet(cand)) this.onLog?.(`${this.symbol} ${strategyAr[id]}: رُفض، ${s}`); continue; }
      const rank = (s.status === "active" ? 100 : s.status === "incomplete" ? 50 : 0) + groupsMet(cand) * 5 + cand.evidence.filter(e => e.met).length;
      if (rank > bestRank) { best = s; bestRank = rank; }
    }
    const o = this.scenario, open = o && (o.status === "waiting" || o.status === "incomplete");
    if (!best) { if (open && now - o.updatedAt > this.cfg.setupExpiryMinutes * MIN) this.close(o, "cancelled", "انتهت المهلة دون تأكيد"); return; }
    const s = best; s.sessionID = ["newyork", "london", "asia"].find(i => this.sessions.running(i, now)); s.newsWarning = this.warning(now);
    if (open && o.strategy === s.strategy && o.direction === s.direction) { s.id = o.id; s.createdAt = o.createdAt; }
    const changed = o?.id !== s.id || o.status !== s.status;
    this.scenario = s; this.scenarioClosedAt = undefined;
    if (changed) {
      this.onScenario?.(s);
      if (s.status === "active") this.alert("scenarioReady", s.id, `سيناريو ${dirAr(s.direction)}`, `${strategyAr[s.strategy]}. الدخول ${this.tx(s.entryLow)} إلى ${this.tx(s.entryHigh)}، الإلغاء ${this.tx(s.invalidation)}.`, now);
    }
  }
  private alert(kind: AlertKind, key: string, title: string, body: string, ts: number) { this.onAlert?.({ kind, key, title: `${this.inst.nameAr}: ${title}`, body, ts, symbol: this.symbol }); }
  private warning(t: number): string | undefined {
    let n: NewsItem | undefined; for (const x of this.news) if (x.isCalendar && x.impact === 1 && x.time > t && x.time - t < HOUR && (!n || x.time < n.time)) n = x;
    return n ? `${n.title} بعد ${Math.floor((n.time - t) / MIN)} دقيقة` : this.newsConnected ? undefined : "لا يوجد مصدر أخبار متصل";
  }
  private trackScenario(ts: number, p: number) {
    const s = this.scenario; if (!s || s.status === "cancelled" || s.status === "completed") return;
    const d = sign(s.direction), active = s.status === "active";
    if ((p - toTicks(this.symbol, s.invalidation)) * d <= 0) return this.close(s, "cancelled", active ? "بلغ السعر منطقة الإلغاء" : "ألغي قبل التأكيد");
    if (s.activatedAt !== undefined) { const e = this.dayEnd(s.activatedAt); if (e !== undefined && ts >= e - MIN) return this.close(s, "cancelled", "اقترب إغلاق اليوم"); }
    if (active) {
      if (s.targets.length && (p - toTicks(this.symbol, s.targets[0].price)) * d >= 0) return this.close(s, "completed", "بلغ الهدف الأول");
      if (ts - (s.activatedAt ?? ts) > this.cfg.maxScenarioMinutes * MIN) this.close(s, "cancelled", "انتهت المدة القصوى");
    }
  }
  private dayEndCache?: { ts: number; end?: number };
  private dayEnd(ts: number) { if (this.dayEndCache?.ts !== ts) this.dayEndCache = { ts, end: windowOf(FULL_DAY, ts)?.end }; return this.dayEndCache.end; }
  private close(old: Scenario, status: ScenarioStatus, note: string) {
    const s = { ...old, status, statusNote: note, updatedAt: this.now }, wasActive = old.status === "active";
    this.scenario = s; this.scenarioClosedAt = this.now; if (wasActive) this.recentCloses.set(s.strategy, this.now);
    this.onScenario?.(s); if (wasActive) this.alert("scenarioChanged", `${s.id}-${status}`, statusAr[status], note, this.now);
  }

  // MARK: entry zones
  /** Zones need the contract's own complete data, no release window, and time left in the exchange day. */
  private zoneBlock(q: DataQuality): string | undefined {
    if (!q.ok) return q.reasons[0] ?? "البيانات غير مكتملة";
    const n = this.newsBlock(this.now); return n ? `نافذة خبر: ${n.title}` : this.nearClose() ? "اقترب إغلاق اليوم" : undefined;
  }
  private updateZones() {
    const now = this.now, c = this.zoneBlock(this.quality(now)) === undefined ? this.context() : undefined; if (!c) { this.zones = {}; return; }
    for (const d of ["long", "short"] as Direction[]) {
      const z = this.zones[d];
      if (z) {
        // A touched zone is followed to its end. An untouched one lives while its levels do.
        if (z.touchedAt !== undefined ? now - z.touchedAt <= this.cfg.maxScenarioMinutes * MIN : zoneHolds(z, c)) continue;
        delete this.zones[d];
      }
      const e = this.zoneEnded[d]; if (e !== undefined && now - e < 10 * MIN) continue;
      const n = buildZone(c, d); if (n) this.zones[d] = n;
    }
  }
  private trackZones(ts: number, p: number) {
    for (const d of ["long", "short"] as Direction[]) {
      const z = this.zones[d]; if (!z) continue; const t = (x: number) => toTicks(this.symbol, x);
      if ((p - t(z.invalidation)) * sign(d) <= 0) { delete this.zones[d]; this.zoneEnded[d] = ts; continue; }
      if (z.touchedAt === undefined) {
        if (p < t(z.low) || p > t(z.high)) continue;
        z.touchedAt = ts;
        if (this.zoneBlock(this.quality(this.now)) === undefined) this.alert("entryZone", z.id, `السعر وصل منطقة ${d === "long" ? "شراء" : "بيع"} محتملة`, `${this.tx(z.low)} إلى ${this.tx(z.high)}. لا يوجد تأكيد بعد. الإلغاء ${this.tx(z.invalidation)}.`, ts);
      } else if (z.targets.length && (p - t(z.targets[0].price)) * sign(d) >= 0) { delete this.zones[d]; this.zoneEnded[d] = ts; }
    }
  }
  private zoneSnapshot(q: DataQuality): EntryZones {
    const blocked = this.zoneBlock(q); if (blocked !== undefined) return { blocked };
    if (!this.lastTrade) return { blocked: "لا توجد بيانات" };
    const p = this.px(this.lastTrade.price), s = this.scenario, pad = 0.5 * (this.atr5 ?? 0) * this.inst.tickSize;
    const out = (d: Direction): EntryZone | undefined => {
      const z0 = this.zones[d]; if (!z0) return undefined;
      const z = { ...z0, distance: p > z0.high ? z0.high - p : p < z0.low ? z0.low - p : 0 };
      z.state = s?.status === "active" && s.direction === d && s.entryHigh >= z.low - pad && s.entryLow <= z.high + pad ? "confirmed" : z.distance === 0 ? "inside" : z.touchedAt !== undefined ? "left" : "waiting";
      return z;
    };
    return { buy: out("long"), sell: out("short") };
  }

  // MARK: alerts
  private sessionAlert(e: SessionEvent, ts: number) {
    if (this.backfilling) return;
    const name = e.id === "day" ? "اليوم" : e.id === "week" ? "الأسبوع" : `جلسة ${this.sessions.nameAr(e.id)}`;
    if ((e.e === "newHigh" || e.e === "newLow") && e.id !== "day") return;
    const [k, t] = { newHigh: ["nh", "قمة جديدة لليوم"], newLow: ["nl", "قاع جديد لليوم"], brokeHigh: ["bh", `اختراق قمة ${name} المنتهية`], brokeLow: ["bl", `كسر قاع ${name} المنتهية`], rejectedHigh: ["rh", `رفض عند قمة ${name}`], rejectedLow: ["rl", `رفض عند قاع ${name}`] }[e.e];
    this.alert("sessionBreak", `${this.symbol}-${k}${e.id}`, t, this.tx(this.px(e.price)), ts);
  }
  private checkPressureShift() {
    const w = this.pressure.window(5, this.now), s = buyShare(w); if (!windowComplete(w) || s === undefined) return;
    const side = s >= 0.6 ? 1 : s <= 0.4 ? -1 : 0; if (side === 0 || side === this.pressureSide) return;
    if (this.pressureSide !== 0) this.alert("pressureShift", `${this.symbol}-p`, `تحول الضغط إلى ${side > 0 ? "الشراء" : "البيع"}`, `خلال 5 دقائق: شراء ${pct(s)}% وبيع ${100 - pct(s)}%`, this.now);
    this.pressureSide = side;
  }
  private checkLiquidityNear() {
    const p = this.lastTrade?.price, a = this.atr1; if (Math.floor(this.now / SEC) % 5 !== 0 || this.book.isEmpty || p === undefined || a === undefined) return;
    for (const side of ["B", "A"] as Side[]) {
      const x = this.liquidity.strongest(this.book, side, this.symbol, this.px(p), this.now, this.separation, 1)[0];
      if (x && Math.abs(x.distance) / this.inst.tickSize <= a) this.alert("liquidityNear", `${this.symbol}-${side}${x.price}`, `اقتراب من سيولة ${side === "B" ? "شراء" : "بيع"}`, `${x.size} عقد عند ${this.tx(x.price)}`, this.now);
    }
    for (const l of this.watcher.levels) if (l.id.startsWith("s:") && Math.abs(l.price - p) <= 0.5 * a) this.alert("sessionBreak", `${this.symbol}-near-${l.id}`, `اقتراب من ${l.name}`, this.tx(this.px(l.price)), this.now);
  }

  // MARK: snapshot
  /** `wallClock` undefined = replay, where the receive clock is the data itself. */
  snapshot(wallClock?: number): MarketSnapshot {
    const now = this.now, q = this.quality(now, wallClock), last = this.lastTrade?.price, price = last === undefined ? undefined : this.px(last), k = this.inst.tickSize;
    let changePct: number | undefined, changeBasis: string | undefined;
    if (last !== undefined) {
      if (this.settlement !== undefined && this.settlement > 0) { changePct = (last - this.settlement) / this.settlement * 100; changeBasis = "التسوية السابقة"; }
      else { const d = this.sessions.finished("day", now), c = d && this.b60.closed.findLast((b: Bar) => b.start < d.end)?.close; if (c !== undefined && c > 0) { changePct = (last - c) / c * 100; changeBasis = "آخر سعر في اليوم السابق"; } }
    }
    const hasBook = !this.book.isEmpty && price !== undefined && this.bookGap === undefined && !this.backfilling, sell = hasBook ? this.liq("A", price) : [], buy = hasBook ? this.liq("B", price) : [];
    const { main, extended } = this.sessions.table(this.symbol, now), a = this.area, v = this.profile.vwap;
    const profile: ProfileSnapshot | undefined = a && v !== undefined ? { poc: this.px(a.poc), vah: this.px(a.vah), val: this.px(a.val), vwap: v * k, volume: this.profile.total } : undefined;
    const top: [number, number][] = []; for (const e of this.profile.volume) { let i = top.length; while (i > 0 && (e[1] > top[i - 1][1] || (e[1] === top[i - 1][1] && e[0] < top[i - 1][0]))) i--; if (i < 3) { top.splice(i, 0, e); if (top.length > 3) top.pop(); } }
    const flow: FlowSnapshot = { ...this.marks, cvd: this.cvd, topExecuted: top.map(([p, size]) => ({ price: this.px(p), size, direction: "long", ts: now, estimated: false, note: "منفّذ اليوم" })) };
    const b5 = this.b5.closed, scale = (x?: number) => x === undefined ? undefined : x * k;
    const context: ContextSnapshot = { trend5: TA.trend(b5), trend15: TA.trend(this.b15.closed), trend60: TA.trend(this.b60.closed), atr1: scale(this.atr1), atr5: scale(this.atr5), atr15: scale(TA.atr(this.b15.closed)), efficiency: TA.efficiency(b5),
      momentum: this.atr5 && b5.length > 3 && last !== undefined ? (last - b5[b5.length - 3].close) / this.atr5 : undefined, marketState: "", intermarket: this.intermarket, riskNotes: this.risk() };
    context.marketState = this.state(context.efficiency);
    const pressure = [1, 5, 15, 30].map(m => this.pressure.window(m, now)); let sc = this.scenario; const ended = sc?.status === "cancelled" || sc?.status === "completed";
    if ((ended && now - (this.scenarioClosedAt ?? 0) > 10 * MIN) || (!q.ok && !ended)) sc = undefined;
    return { symbol: this.symbol, source: this.source, quality: q, price, bid: hasBook ? this.px(this.book.bestBid!) : undefined, ask: hasBook ? this.px(this.book.bestAsk!) : undefined, changePct, changeBasis, sellLiquidity: sell, buyLiquidity: buy,
      bookCoverage: hasBook ? `${this.tx(this.px(minKey(this.book.bids)!))} إلى ${this.tx(this.px(maxKey(this.book.asks)!))}` : undefined, bookPressure: hasBook ? this.bookPressure() : undefined, pressure, sessions: main, extendedSessions: extended, profile, flow, context, scenario: sc,
      zones: this.zoneSnapshot(q), provenance: this.provenance(price, changePct, changeBasis, sell, buy, pressure, profile, main), clockOffset: this.clockOffset, generatedAt: now };
  }
  private state(e?: number): string {
    if (e === undefined) return "بيانات غير كافية"; const b = this.b5.closed, long = TA.atr(b, Math.min(60, Math.max(14, b.length - 1)));
    if (this.atr5 !== undefined && long !== undefined && this.atr5 > 1.8 * long) return "تقلب مرتفع";
    return e >= 0.35 ? (b.at(-1)?.close ?? 0) > (b.at(-21)?.close ?? 0) ? "اتجاه صاعد" : "اتجاه هابط" : "نطاق عرضي";
  }
  private risk(): string[] {
    const r: string[] = [], b = this.book.bestBid, a = this.book.bestAsk, n = this.newsBlock(this.now), d = this.sessions.running("day", this.now), s = this.scenario;
    if (b !== undefined && a !== undefined && a - b >= 4) r.push(`فارق السعر واسع: ${a - b} تكات`);
    if (n) r.push(`نافذة خبر: ${n.title}`);
    if (d && d.end - this.now < 30 * MIN) r.push("أقل من 30 دقيقة على إغلاق اليوم");
    if (s?.status === "active") r.push(`المخاطرة لكل عقد من طرف النطاق: ${Fmt.number(Math.abs((s.direction === "long" ? s.entryHigh : s.entryLow) - s.invalidation) * this.inst.pointValue, 0)} دولار`);
    return r;
  }
  private provenance(price: number | undefined, ch: number | undefined, basis: string | undefined, sell: LiquidityLevel[], buy: LiquidityLevel[], w: PressureWindow[], prof: ProfileSnapshot | undefined, ses: SessionRange[]): ProvenanceItem[] {
    const s = this.source; if (!s) return [];
    const source = `${s.provider} · ${s.contract} · ${kindAr[s.kind]}`, out: ProvenanceItem[] = [], T = this.tx, a = (id: string, value: string, method: string, t = this.now) => { out.push({ id, value, source, method, eventTime: t }); };
    if (price !== undefined) a("السعر الحالي", T(price), "آخر صفقة منفذة", this.lastTrade!.ts);
    if (ch !== undefined) a("نسبة التغير", `${Fmt.number(ch, 2)}%`, `السعر مقابل ${basis ?? ""}`);
    for (const l of sell) a(`سيولة بيع ${T(l.price)}`, `${l.size}`, "مجموع الأوامر المعلقة المرئية عند السعر");
    for (const l of buy) a(`سيولة شراء ${T(l.price)}`, `${l.size}`, "مجموع الأوامر المعلقة المرئية عند السعر");
    for (const x of w) { const b = buyShare(x); if (b !== undefined) a(`ضغط ${x.minutes} دقيقة`, `شراء ${Fmt.number(b * 100, 0)}%`, `شراء عدواني ${x.buy} ÷ (شراء + بيع ${x.sell})، غير محدد ${x.unknown}${windowComplete(x) ? "" : "، نافذة غير مكتملة"}`); }
    const b = !this.book.isEmpty && !this.backfilling ? this.bookPressure() : undefined;
    if (b) a("ضغط السيولة", `شراء ${Fmt.number(b.buyShare * 100, 0)}%`, `الأوامر المعلقة المرئية: شراء ${b.bid} مقابل بيع ${b.ask} ضمن ${T(b.range)} من السعر في كل جانب، متوسط آخر 10 ثوانٍ. قد تُسحب قبل التنفيذ`);
    if (prof) { a("VWAP", T(prof.vwap), "Σ(سعر×حجم) ÷ Σ حجم لليوم من البيانات المستلمة"); a("POC", T(prof.poc), "السعر الأعلى حجماً لليوم"); a("VAH / VAL", `${T(prof.vah)} / ${T(prof.val)}`, "نطاق 70% من حجم اليوم"); }
    const zs = this.zoneSnapshot(this.quality(this.now));
    for (const z of [zs.buy, zs.sell]) if (z) a(`منطقة ${z.direction === "long" ? "شراء" : "بيع"}`, `${T(z.low)} / ${T(z.high)}`, `${zoneReason(z)} الإلغاء خلف المنطقة بهامش من متوسط حركة 5 دقائق`, z.createdAt);
    for (const r of ses) a(r.nameAr, `${T(r.high)} / ${T(r.low)}`, `أعلى وأدنى صفقة في الجلسة${r.complete ? "" : "، تغطية جزئية"}`);
    return out;
  }
}
