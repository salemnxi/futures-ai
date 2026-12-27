import { CME, FULL_DAY, Window, isTrading, windowOf } from "../core/sessions";
import { DAY, Fmt, HOUR, SEC, civil, local, nowUs, parseIso } from "../core/time";
import { SYMBOLS, Sym } from "../core/types";
import { Json, getJson } from "./http";

/** A free reference price. It is never the futures contract, has no trades or depth, and never reaches the engines. */
export interface FreeQuote { symbol: Sym; price: number; changePct?: number; /** What the number is, in the user's words. */ instrument: string; source: string; sourceTime: number; received: number }
/** High, low and close of the last finished day, from the same free source as the price. */
export interface FreeLevels { symbol: Sym; high: number; low: number; close: number; day: string; source: string }
const NY = "America/New_York", num = (v: unknown) => { const n = typeof v === "number" ? v : typeof v === "string" && v.trim() ? Number(v) : NaN; return Number.isFinite(n) ? n : undefined; };

/** Seconds between requests. The gold service bans rapid calls; the Nasdaq plan allows 800 a day. */
export function interval(s: Sym, t: number): number {
  if (s === "GC") return isTrading(CME.state(t)) ? 30 : 300;
  const c = civil(NY, t), m = c.h * 60 + c.min; return c.wd >= 1 && c.wd <= 5 && m >= 565 && m <= 965 ? 60 : 1800;
}
/** The last exchange day that has finished. Spot gold keeps nearly the same hours as the contract. */
export function finishedDay(t: number): Window | undefined {
  for (let k = 0; k < 10; k++) { const w = windowOf(FULL_DAY, t - k * DAY); if (w && w.end <= t && isTrading(CME.state(w.start + 6 * HOUR))) return w; }
  return undefined;
}
const range = (h?: number, l?: number, c?: number): [number, number, number] | undefined => h !== undefined && l !== undefined && c !== undefined && l > 0 && h >= l && c >= l && c <= h ? [h, l, c] : undefined;
export function goldDay(o: Json | undefined, day: string): FreeLevels | undefined { const r = o && range(num(o.high), num(o.low), num(o.close)); return r && { symbol: "GC", high: r[0], low: r[1], close: r[2], day, source: "gold-api.com" }; }
/** Newest row whose session has closed in New York. */
export function qqqDay(o: Json | undefined, t: number): FreeLevels | undefined {
  for (const x of Array.isArray(o?.values) ? o.values : []) {
    const r = range(num(x?.high), num(x?.low), num(x?.close)), p = /^(\d{4})-(\d\d)-(\d\d)/.exec(String(x?.datetime ?? "")); if (!r || !p) continue;
    const end = local(NY, +p[1], +p[2], +p[3], 16 * 60 + 15); if (end <= t) return { symbol: "NQ", high: r[0], low: r[1], close: r[2], day: Fmt.arabicDay(end - 6 * HOUR), source: "Twelve Data" };
  }
  return undefined;
}
export function gold(o: Json | undefined, received: number): FreeQuote | undefined {
  const t = typeof o?.updatedAt === "string" ? parseIso(o.updatedAt) : undefined; if (!o || o.symbol !== "XAU" || o.currency !== "USD" || typeof o.price !== "number" || !(o.price > 0) || t === undefined) return undefined;
  return { symbol: "GC", price: o.price, instrument: "أونصة الذهب الفورية XAU/USD", source: "gold-api.com", sourceTime: t, received };
}
export function qqq(o: Json | undefined, received: number): FreeQuote | undefined {
  const p = num(o?.close), t = num(o?.last_quote_at) ?? num(o?.timestamp), c = num(o?.previous_close); if (!o || o.symbol !== "QQQ" || !p || p <= 0 || t === undefined) return undefined;
  return { symbol: "NQ", price: p, changePct: c && c > 0 ? (p / c - 1) * 100 : undefined, instrument: "صندوق QQQ الذي يتبع ناسداك 100", source: "Twelve Data", sourceTime: Math.trunc(t) * SEC, received };
}
export class FreeQuotes {
  onLevels?: (l: FreeLevels) => void; onQuote?: (q: FreeQuote) => void; onError?: (s: Sym, m: string) => void;
  private timer?: NodeJS.Timeout; private next: Record<Sym, number> = { GC: 0, NQ: 0 }; private nextLevels: Record<Sym, number> = { GC: 0, NQ: 0 };
  /** `key`: the user's own free Twelve Data key, needed only for Nasdaq. */
  constructor(private key?: string, private goldKey?: string) {}
  start() { if (!this.key) this.onError?.("NQ", "أضف مفتاح Twelve Data المجاني من الإعدادات"); this.timer = setInterval(() => this.tick(), 5000); this.tick(); }
  stop() { clearInterval(this.timer); this.timer = undefined; }
  private tick() {
    const n = nowUs();
    for (const s of SYMBOLS) { if (n >= this.nextLevels[s]) void this.levels(s, n); if (n >= this.next[s] && (s === "GC" || this.key)) void this.quote(s, n); }
  }
  private async quote(s: Sym, n: number) {
    this.next[s] = n + interval(s, n) * SEC;
    const { code, body } = s === "GC" ? await getJson("https://api.gold-api.com/price/XAU") : await getJson("https://api.twelvedata.com/quote?symbol=QQQ", { Authorization: `apikey ${this.key}` });
    if (!this.timer) return; const x = code === 200 ? s === "GC" ? gold(body, nowUs()) : qqq(body, nowUs()) : undefined; if (x) return this.onQuote?.(x);
    this.next[s] = nowUs() + 60 * SEC; this.onError?.(s, s === "NQ" && (code === 401 || body?.code === 401) ? "رُفض مفتاح Twelve Data" : code === 429 || body?.code === 429 ? "انتهى حد الطلبات المجانية" : "تعذر الوصول إلى المصدر المجاني");
  }
  /** Once an hour. The free gold plan allows ten of these requests an hour. */
  private async levels(s: Sym, n: number) {
    const k = s === "GC" ? this.goldKey : this.key; if (!k) return; this.nextLevels[s] = n + HOUR; const w = s === "GC" ? finishedDay(n) : undefined; if (s === "GC" && !w) return;
    const { code, body } = w ? await getJson(`https://api.gold-api.com/ohlc/XAU?startTimestamp=${w.start / SEC}&endTimestamp=${w.end / SEC}`, { "x-api-key": k }) : await getJson("https://api.twelvedata.com/time_series?symbol=QQQ&interval=1day&outputsize=2", { Authorization: `apikey ${k}` });
    if (!this.timer) return; const l = code === 200 ? w ? goldDay(body, Fmt.arabicDay(w.end)) : qqqDay(body, nowUs()) : undefined; if (l) return this.onLevels?.(l);
    this.nextLevels[s] = nowUs() + 900 * SEC; if (s === "GC" && (code === 401 || code === 403)) this.onError?.(s, "رُفض مفتاح gold-api.com");
  }
}
