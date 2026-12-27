import { MIN, SEC } from "./time";
import { Bar } from "./bars";
import { Direction } from "./types";

/** kind: +1 resistance type (a high), -1 support type (a low). */
export interface RefLevel { id: string; name: string; price: number; kind: number }
export interface Hit { level: RefLevel; ts: number; extreme: number; dir: Direction }
interface St { beyondSince?: number; extreme: number; closedBeyondAt?: number }

/** Follows price around fixed reference levels and reports sweeps and failed breakouts. */
export class LevelWatcher {
  private st = new Map<string, St>(); private keys: string[] = [];
  levels: RefLevel[] = []; readonly sweeps: Hit[] = []; readonly failed: Hit[] = [];
  set(n: RefLevel[]) {
    this.levels = n; this.keys = n.map(l => `${l.id}@${l.price}`);
    if (this.st.size > new Set(this.keys).size + 50) for (const k of this.st.keys()) if (!this.keys.includes(k)) this.st.delete(k);
  }
  private static push(a: Hit[], h: Hit) { a.push(h); if (a.length > 50) a.splice(0, 25); }
  /** Every trade. A sweep = price trades beyond the level, then back inside within the time limit. */
  trade(ts: number, price: number, returnSec: number, maxDepth: number) {
    for (let i = 0; i < this.levels.length; i++) {
      const l = this.levels[i], beyond = (price - l.price) * l.kind;
      if (Math.abs(price - l.price) > maxDepth * 2) continue;
      const key = this.keys[i]; let s = this.st.get(key);
      if (beyond > 0) {
        if (!s) this.st.set(key, s = { extreme: price });
        if (s.beyondSince === undefined) { s.beyondSince = ts; s.extreme = price; }
        if ((price - s.extreme) * l.kind > 0) s.extreme = price;
      } else if (beyond < 0 && s?.beyondSince !== undefined) {
        const depth = (s.extreme - l.price) * l.kind;
        if (ts - s.beyondSince <= returnSec * SEC && depth >= 2 && depth <= maxDepth) LevelWatcher.push(this.sweeps, { level: l, ts, extreme: s.extreme, dir: l.kind > 0 ? "short" : "long" });
        s.beyondSince = undefined;
      }
    }
  }
  /** Every closed 1 minute bar. A failed breakout = a close beyond the level, then a close back inside. */
  close(bar: Bar, endTs: number, maxMinutes: number) {
    for (let i = 0; i < this.levels.length; i++) {
      const l = this.levels[i], key = this.keys[i], beyond = (bar.close - l.price) * l.kind; let s = this.st.get(key);
      if (beyond > 0) {
        if (!s) this.st.set(key, s = { extreme: bar.close });
        s.closedBeyondAt ??= endTs;
        const e = l.kind > 0 ? bar.high : bar.low; if ((e - s.extreme) * l.kind > 0) s.extreme = e;
      } else if (beyond < 0 && s?.closedBeyondAt !== undefined) {
        if (endTs - s.closedBeyondAt <= maxMinutes * MIN) LevelWatcher.push(this.failed, { level: l, ts: endTs, extreme: s.extreme, dir: l.kind > 0 ? "short" : "long" });
        s.closedBeyondAt = undefined;
      }
    }
  }
}
/** Diagonal bid/ask imbalance on a footprint bar. */
export function stacked(bar: Bar, ratio: number, count: number, minVolume: number): { buy: number[]; sell: number[] } {
  if (bar.high <= bar.low) return { buy: [], sell: [] };
  const f = bar.footprint, bid = (p: number) => f.get(p)?.[0] ?? 0, ask = (p: number) => f.get(p)?.[1] ?? 0;
  const runs = (test: (p: number) => boolean) => {
    const out: number[] = []; let run: number[] = [];
    for (let p = bar.low; p <= bar.high + 1; p++) if (p <= bar.high && test(p)) run.push(p); else { if (run.length >= count) out.push(...run); run = []; }
    return out;
  };
  return {
    buy: runs(p => ask(p) >= minVolume && ask(p) >= ratio * Math.max(bid(p - 1), 1)),
    sell: runs(p => bid(p) >= minVolume && bid(p) >= ratio * Math.max(ask(p + 1), 1)),
  };
}
