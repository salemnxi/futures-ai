import { DAY, HOUR, MIN, SEC, civil, local, pad } from "./time";
import { BreakState, SessionRange, Sym, toPrice } from "./types";

export interface SessionDef { id: string; nameAr: string; tz: string; startMin: number; endMin: number }
/** Local hours in each city, so clock changes are handled by the time zone database. */
export const DEFAULT_SESSIONS: SessionDef[] = [
  { id: "asia", nameAr: "آسيا", tz: "Asia/Tokyo", startMin: 540, endMin: 930 },
  { id: "london", nameAr: "لندن", tz: "Europe/London", startMin: 480, endMin: 990 },
  { id: "newyork", nameAr: "نيويورك", tz: "America/New_York", startMin: 480, endMin: 1020 },
];
export const FULL_DAY: SessionDef = { id: "day", nameAr: "اليوم الكامل", tz: "America/Chicago", startMin: 1020, endMin: 960 };
export interface Window { start: number; end: number }

/** The session window that contains `ts`. Handles sessions that cross midnight and clock changes. */
export function windowOf(d: SessionDef, ts: number): Window | undefined {
  const c = civil(d.tz, ts);
  for (const off of [-1, 0]) {
    const start = local(d.tz, c.y, c.m, c.d + off, d.startMin), end = local(d.tz, c.y, c.m, c.d + off + (d.endMin <= d.startMin ? 1 : 0), d.endMin);
    if (ts >= start && ts < end) return { start, end };
  }
  return undefined;
}
/** Start of the exchange day for ts, reusing the cached value while it still applies. */
export const fastDayStart = (ts: number, cached: number) => cached > 0 && ts >= cached && ts < cached + 23 * HOUR ? cached : windowOf(FULL_DAY, ts)?.start;

const CT = "America/Chicago";
/** Trade dates with no Globex session for metals and equity indices.
 *  Source: cmegroup.com/trading-hours, read 2026-12-27. CME finalises hours about two weeks ahead, so recheck. */
const CLOSED: Record<string, string> = { "2026-12-25": "عيد الميلاد", "2027-01-01": "رأس السنة", "2027-03-26": "الجمعة العظيمة", "2027-12-24": "عيد الميلاد" };
/** Trade dates with an early halt. The exact minute differs by product, so the app labels the day and relies on live data. */
const MODIFIED: Record<string, string> = {
  "2027-01-18": "يوم مارتن لوثر كينغ", "2027-02-15": "يوم الرؤساء", "2027-05-31": "يوم الذكرى", "2027-06-18": "جونتينث", "2027-07-05": "يوم الاستقلال", "2027-09-06": "عيد العمال", "2027-11-25": "عيد الشكر", "2027-11-26": "عيد الشكر",
};
export interface MarketState { s: "open" | "dailyBreak" | "weekend" | "holiday" | "modified"; name?: string }
export const stateAr = (m: MarketState) =>
  m.s === "open" ? "السوق مفتوح" : m.s === "dailyBreak" ? "استراحة يومية" : m.s === "weekend" ? "عطلة نهاية الأسبوع" : m.s === "holiday" ? `عطلة: ${m.name}` : `ساعات معدلة: ${m.name}`;
export const isTrading = (m: MarketState) => m.s === "open" || m.s === "modified";
export const CME = {
  /** Globex day runs 17:00 to 16:00 Chicago time; it carries the date of its close. */
  tradeDate(ts: number): string { const c = civil(CT, ts + 7 * HOUR); return `${pad(c.y, 4)}-${pad(c.m)}-${pad(c.d)}`; },
  state(ts: number): MarketState {
    const c = civil(CT, ts);
    if (c.wd === 6 || (c.wd === 0 && c.h < 17) || (c.wd === 5 && c.h >= 16)) return { s: "weekend" };
    if (c.h === 16) return { s: "dailyBreak" };
    const td = CME.tradeDate(ts);
    return CLOSED[td] ? { s: "holiday", name: CLOSED[td] } : MODIFIED[td] ? { s: "modified", name: MODIFIED[td] } : { s: "open" };
  },
  /** Next time trading starts, at or after `ts`. Opens fall on whole hours. */
  nextOpen(ts: number): number {
    if (isTrading(CME.state(ts))) return ts;
    let t = ts - ts % HOUR + HOUR;
    for (let i = 0; i < 14 * 24; i++) { if (isTrading(CME.state(t))) return t; t += HOUR; }
    return t;
  },
  /** Whole trading hours between two times, counted up to `cap`. Weekends, breaks and holidays do not count. */
  tradingHours(from: number, to: number, cap = 30): number {
    let t = from + HOUR / 2, n = 0;
    while (t < to && n < cap) { if (isTrading(CME.state(t))) n++; t += HOUR; if (t - from > 14 * DAY) return cap; }
    return n;
  },
  /** Start of the exchange week (Sunday 17:00 Chicago). */
  weekStart(ts: number): number {
    const c = civil(CT, ts + 7 * HOUR);
    // Sunday evening shifts to Monday. Saturday and Sunday daytime still belong to the week before.
    return local(CT, c.y, c.m, c.d - (c.wd + 6) % 7 - 1, 1020);
  },
};

export interface Range { id: string; start: number; end: number; high: number; low: number; complete: boolean; highBroken: boolean; lowBroken: boolean; highRejected: boolean; lowRejected: boolean }
export type SessionEvent = { e: "newHigh" | "newLow" | "brokeHigh" | "brokeLow" | "rejectedHigh" | "rejectedLow"; id: string; price: number };

/** Highs and lows per session, from executed trades only. */
export class SessionEngine {
  readonly defs: SessionDef[]; private ids: string[]; private win: (Window | undefined)[]; private next: number[];
  /** Ranges per session id, newest last. */
  readonly ranges = new Map<string, Range[]>();
  private coverageStart?: number; private coverageGap = 0;
  constructor(defs: SessionDef[] = DEFAULT_SESSIONS) {
    this.defs = [...defs, FULL_DAY]; this.ids = [...this.defs.map(d => d.id), "week"]; this.win = this.ids.map(() => undefined); this.next = this.ids.map(() => 0);
  }
  private list(id: string) { let l = this.ranges.get(id); if (!l) this.ranges.set(id, l = []); return l; }
  restore(old: Range[]) { for (const r of [...old].sort((a, b) => a.start - b.start)) this.list(r.id).push({ ...r }); }
  private window(i: number, ts: number): Window | undefined {
    const w = this.win[i];
    if (w && ts >= w.start && ts < w.end) return w;
    if (!w && ts < this.next[i]) return undefined;
    if (i === this.defs.length) { const s = CME.weekStart(ts); this.win[i] = { start: s, end: CME.weekStart(s + 8 * DAY) }; }
    else { this.win[i] = windowOf(this.defs[i], ts); if (!this.win[i]) this.next[i] = ts - ts % MIN + MIN; }
    return this.win[i];
  }
  /** Returns notable events. `tolerance` in ticks: how far price must come back for a break to count as rejected. */
  trade(ts: number, price: number, tolerance: number): SessionEvent[] {
    this.coverageStart ??= ts;
    const out: SessionEvent[] = [];
    for (let i = 0; i < this.ids.length; i++) {
      const id = this.ids[i], l = this.list(id), n = l.length;
      // Finished ranges: did price trade through them?
      for (let j = Math.max(0, n - 2); j < n; j++) {
        const r = l[j];
        if (ts < r.end || !(j === n - 1 || ts < l[n - 1].end)) continue;
        if (price > r.high) { if (!r.highBroken) { r.highBroken = true; out.push({ e: "brokeHigh", id, price: r.high }); } else r.highRejected = false; }
        else if (r.highBroken && !r.highRejected && price <= r.high - tolerance) { r.highRejected = true; out.push({ e: "rejectedHigh", id, price: r.high }); }
        if (price < r.low) { if (!r.lowBroken) { r.lowBroken = true; out.push({ e: "brokeLow", id, price: r.low }); } else r.lowRejected = false; }
        else if (r.lowBroken && !r.lowRejected && price >= r.low + tolerance) { r.lowRejected = true; out.push({ e: "rejectedLow", id, price: r.low }); }
      }
      const w = this.window(i, ts); if (!w) continue;
      const last = l[n - 1];
      // A range restored from the log has the same start and is continued, not duplicated.
      if (last?.start !== w.start) {
        l.push({ id, start: w.start, end: w.end, high: price, low: price, complete: this.coverageStart <= w.start && this.coverageGap < w.start, highBroken: false, lowBroken: false, highRejected: false, lowRejected: false });
        if (l.length > 6) l.shift();
      } else {
        if (price > last.high) { last.high = price; out.push({ e: "newHigh", id, price }); }
        if (price < last.low) { last.low = price; out.push({ e: "newLow", id, price }); }
      }
    }
    return out;
  }
  markGap(ts: number) { this.coverageGap = ts; for (const l of this.ranges.values()) { const r = l[l.length - 1]; if (r && ts >= r.start && ts < r.end) r.complete = false; } }
  nameAr(id: string) { return id === "week" ? "الأسبوع الحالي" : id === "prevday" ? "اليوم السابق" : id === "prevweek" ? "الأسبوع السابق" : this.defs.find(d => d.id === id)?.nameAr ?? id; }
  finished(id: string, now: number) { return this.ranges.get(id)?.findLast(r => r.end <= now); }
  running(id: string, now: number) { return this.ranges.get(id)?.findLast(r => r.start <= now && now < r.end); }
  table(symbol: Sym, now: number): { main: SessionRange[]; extended: SessionRange[] } {
    const row = (r: Range, nameAr: string, id: string, now: number): SessionRange => {
      const active = now < r.end, st = (b: boolean, rej: boolean): BreakState => active ? "running" : b ? (rej ? "rejected" : "broken") : "none";
      return { id, nameAr, start: r.start, end: r.end, high: toPrice(symbol, r.high), low: toPrice(symbol, r.low), highState: st(r.highBroken, r.highRejected), lowState: st(r.lowBroken, r.lowRejected), complete: r.complete, active };
    };
    const main: SessionRange[] = [], extended: SessionRange[] = [];
    for (const d of this.defs) { const r = this.ranges.get(d.id)?.at(-1); if (r) main.push(row(r, d.nameAr, d.id, now)); }
    const days = this.ranges.get("day") ?? [], last = days.at(-1), prev = days.at(-2);
    if (last && prev && CME.tradingHours(prev.end, last.start) < 3) main.push(row(prev, "اليوم السابق", "prevday", Math.max(now, last.start)));
    const w = this.ranges.get("week") ?? [], wl = w.at(-1), wp = w.at(-2);
    if (wl) extended.push(row(wl, "الأسبوع الحالي", "week", now));
    if (wp) extended.push(row(wp, "الأسبوع السابق", "prevweek", now));
    return { main, extended };
  }
}
/** Candle countdowns. `exchangeNow` must come from the data clock, not from a free-running timer. */
export const FRAMES: [number, string][] = [[60, "دقيقة"], [120, "دقيقتان"], [300, "5 دقائق"], [900, "15 دقيقة"], [1800, "30 دقيقة"], [3600, "ساعة"]];
export const remaining = (seconds: number, exchangeNow: number) => { const len = seconds * SEC; return Math.floor((len - exchangeNow % len + SEC - 1) / SEC); };
export const timerText = (s: number) => `${pad(Math.floor(s / 60))}:${pad(s % 60)}`;
