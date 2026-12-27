import { SEC } from "./time";
import { Aggressor } from "./types";

export interface Bar {
  start: number; open: number; high: number; low: number; close: number; buy: number; sell: number; unknown: number;
  /** Cumulative volume delta at the close of the bar. */ cvd: number;
  /** price -> [sell volume at bid, buy volume at ask]. Only on 1 minute bars. */ footprint: Map<number, [number, number]>;
}
export const newBar = (start: number, p: number): Bar => ({ start, open: p, high: p, low: p, close: p, buy: 0, sell: 0, unknown: 0, cvd: 0, footprint: new Map() });
export const volume = (b: Bar) => b.buy + b.sell + b.unknown;

/** Builds bars on UTC boundaries from trades. A period without trades produces no bar: nothing is filled in. */
export class BarSeries {
  readonly closed: Bar[] = []; current?: Bar;
  constructor(readonly seconds: number, private withFootprint = false, private keep = 1500) {}
  /** Closes the running bar when time has passed its end. Returns true when a bar closed. */
  advance(ts: number): boolean {
    const c = this.current; if (!c || ts < c.start + this.seconds * SEC) return false;
    this.closed.push(c); this.current = undefined;
    if (this.closed.length > this.keep + 200) this.closed.splice(0, this.closed.length - this.keep);
    return true;
  }
  add(ts: number, price: number, size: number, agg: Aggressor, cvd: number) {
    this.advance(ts);
    const b = this.current ??= newBar(ts - ts % (this.seconds * SEC), price);
    if (price > b.high) b.high = price; if (price < b.low) b.low = price; b.close = price; b.cvd = cvd; b[agg] += size;
    if (this.withFootprint && agg !== "unknown") { let f = b.footprint.get(price); if (!f) b.footprint.set(price, f = [0, 0]); f[agg === "buy" ? 1 : 0] += size; }
  }
}

export interface Swing { index: number; price: number; isHigh: boolean; cvd: number; ts: number }
export const TA = {
  /** Average true range over the last n closed bars, in ticks. */
  atr(bars: Bar[], n = 14): number | undefined {
    if (bars.length <= n) return undefined;
    let sum = 0; for (let i = bars.length - n; i < bars.length; i++) { const b = bars[i], pc = bars[i - 1].close; sum += Math.max(b.high - b.low, Math.abs(b.high - pc), Math.abs(b.low - pc)); }
    return sum / n;
  },
  /** Kaufman efficiency ratio: 1 = straight line, 0 = no net movement. */
  efficiency(bars: Bar[], n = 20): number | undefined {
    if (bars.length <= n) return undefined;
    let path = 0; const a = bars.length - n - 1; for (let i = a + 1; i < bars.length; i++) path += Math.abs(bars[i].close - bars[i - 1].close);
    return path === 0 ? 0 : Math.abs(bars[bars.length - 1].close - bars[a].close) / path;
  },
  /** Fractal swings: an extreme with `k` lower (higher) bars on both sides. Confirmed only after those bars closed. */
  swings(bars: Bar[], lookback = 80, k = 2): Swing[] {
    const out: Swing[] = []; if (bars.length < 2 * k + 1) return out;
    for (let i = Math.max(k, bars.length - lookback); i < bars.length - k; i++) {
      const b = bars[i]; let hi = true, lo = true;
      for (let j = 1; j <= k; j++) { if (bars[i - j].high >= b.high || bars[i + j].high > b.high) hi = false; if (bars[i - j].low <= b.low || bars[i + j].low < b.low) lo = false; }
      if (hi) out.push({ index: i, price: b.high, isHigh: true, cvd: b.cvd, ts: b.start });
      if (lo) out.push({ index: i, price: b.low, isHigh: false, cvd: b.cvd, ts: b.start });
    }
    return out;
  },
  /** +1 higher highs and higher lows, -1 lower highs and lower lows, 0 otherwise. */
  trend(bars: Bar[]): number {
    const s = TA.swings(bars), h = s.filter(x => x.isHigh).slice(-2).map(x => x.price), l = s.filter(x => !x.isHigh).slice(-2).map(x => x.price);
    if (h.length !== 2 || l.length !== 2) return 0;
    const c = bars[bars.length - 1].close;
    return h[1] > h[0] && l[1] > l[0] && c > l[1] ? 1 : h[1] < h[0] && l[1] < l[0] && c < h[1] ? -1 : 0;
  },
};
