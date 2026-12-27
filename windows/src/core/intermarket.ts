import { MIN } from "./time";
import { Bar } from "./bars";
import { RelatedMarket } from "./types";

/** Rolling correlation of one minute returns. Shown only with enough samples; never assumed constant. */
export class IntermarketEngine {
  private closes = new Map<string, Map<number, number>>();
  add(name: string, close: number, minute: number) {
    let m = this.closes.get(name); if (!m) this.closes.set(name, m = new Map()); m.set(minute, close);
    if (m.size > 400) for (const k of m.keys()) if (k <= minute - 300 * MIN) m.delete(k);
  }
  snapshot(bars: Bar[], minSamples = 60): RelatedMarket[] {
    const own = new Map(bars.slice(-241).map(b => [b.start, b.close])), out: RelatedMarket[] = [];
    for (const [id, c] of this.closes) {
      const t = [...c.keys()].sort((a, b) => a - b), first = c.get(t[0]), last = c.get(t[t.length - 1]); if (!first || last === undefined) continue;
      const x: number[] = [], y: number[] = [];
      for (const m of t) { const a = c.get(m - MIN), b = c.get(m)!, oa = own.get(m - MIN), ob = own.get(m); if (a && oa && ob !== undefined) { x.push(b / a - 1); y.push(ob / oa - 1); } }
      out.push({ id, changePct: (last / first - 1) * 100, correlation: x.length >= minSamples ? corr(x, y) : undefined, samples: x.length });
    }
    return out.sort((a, b) => a.id < b.id ? -1 : 1);
  }
}
function corr(x: number[], y: number[]): number | undefined {
  const n = x.length, mx = x.reduce((a, b) => a + b, 0) / n, my = y.reduce((a, b) => a + b, 0) / n; let a = 0, b = 0, c = 0;
  for (let i = 0; i < n; i++) { a += (x[i] - mx) * (y[i] - my); b += (x[i] - mx) ** 2; c += (y[i] - my) ** 2; }
  return b > 0 && c > 0 ? a / Math.sqrt(b * c) : undefined;
}
