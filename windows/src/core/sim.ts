import { DAY, HOUR, MIN, SEC, nowUs, rnd } from "./time";
import { OrderBook } from "./flow";
import { MarketEvent, MarketFeed, FeedSink, SYMBOLS, Side, Sym, ev, toTicks } from "./types";

/** SplitMix64 on two 32 bit halves: the same sequence as the Mac version, without slow big integers. */
export class SplitMix {
  private h: number; private l: number;
  constructor(seed: number) { this.h = Math.floor(seed / 2 ** 32) >>> 0; this.l = seed >>> 0; }
  private static mul(ah: number, al: number, bh: number, bl: number): [number, number] {
    const a0 = al & 0xffff, a1 = al >>> 16, b0 = bl & 0xffff, b1 = bl >>> 16, p00 = a0 * b0, p01 = a0 * b1, p10 = a1 * b0, mid = (p00 >>> 16) + (p01 & 0xffff) + (p10 & 0xffff);
    const carry = a1 * b1 + (p01 >>> 16) + (p10 >>> 16) + (mid >>> 16);
    return [(Math.imul(ah, bl) + Math.imul(al, bh) + carry) >>> 0, ((mid << 16) | (p00 & 0xffff)) >>> 0];
  }
  private next(): [number, number] {
    const lo = this.l + 0x7f4a7c15; this.l = lo >>> 0; this.h = (this.h + 0x9e3779b9 + (lo > 0xffffffff ? 1 : 0)) >>> 0;
    let h = this.h, l = this.l;
    [h, l] = SplitMix.mul((h ^ (h >>> 30)) >>> 0, (l ^ ((l >>> 30) | (h << 2))) >>> 0, 0xbf58476d, 0x1ce4e5b9);
    [h, l] = SplitMix.mul((h ^ (h >>> 27)) >>> 0, (l ^ ((l >>> 27) | (h << 5))) >>> 0, 0x94d049bb, 0x133111eb);
    return [(h ^ (h >>> 31)) >>> 0, (l ^ ((l >>> 31) | (h << 1))) >>> 0];
  }
  unit() { const [h, l] = this.next(); return (h * 2 ** 21 + (l >>> 11)) / 2 ** 53; }
  gauss() { const r = Math.sqrt(-2 * Math.log(Math.max(this.unit(), 1e-12))); return r * Math.cos(2 * Math.PI * this.unit()); }
  int(a: number, b: number) { const [h, l] = this.next(), n = b - a + 1; return a + ((h % n) * (2 ** 32 % n) + l) % n; }
}

const DEPTH = 120;
/** Synthetic order-level market for the demo mode and for tests. Not a forecast and not derived from real prices:
 *  the base values are round numbers on purpose and the app labels everything from here as simulation. */
export class SimMarket {
  private rng: SplitMix; private fair: number; private sigma: number; private drift = 0; private regimeEnd = 0; private book = new OrderBook(); private nextID = 1; private fifo = new Map<number, number[]>();
  /** trends false = pure random walk. Any strategy that shows an edge on it is reading the future. */
  constructor(readonly symbol: Sym, seed: number, private trends = true) { this.rng = new SplitMix(seed); this.fair = toTicks(symbol, symbol === "GC" ? 1000 : 10000); this.sigma = symbol === "GC" ? 0.9 : 1.6; }
  private regime(ts: number) { if (this.trends && ts >= this.regimeEnd) { this.regimeEnd = ts + this.rng.int(15, 50) * MIN; this.drift = [-0.05, -0.02, 0, 0, 0.02, 0.05][this.rng.int(0, 5)] * this.sigma; } }
  /** Past trades only, one step per second. */
  history(from: number, to: number): MarketEvent[] {
    const out: MarketEvent[] = [];
    for (let t = from - from % SEC; t < to; t += SEC) {
      this.regime(t); const before = this.fair; this.fair += this.drift + this.sigma * this.rng.gauss(); const up = this.fair > before, n = this.rng.int(0, 3);
      for (let k = 0; k < n; k++) { const agg = this.rng.unit() < (up ? 0.68 : 0.32) ? "buy" : "sell"; out.push(ev(t + k * SEC / 5, to, { k: "trade", price: rnd(this.fair), size: this.rng.int(1, 6), agg })); }
    }
    return out;
  }
  private add(side: Side, price: number, size: number, ts: number, out: MarketEvent[], snap = false) {
    const id = this.nextID++, f = this.fifo.get(price); this.book.apply("A", id, side, price, size); if (f) f.push(id); else this.fifo.set(price, [id]);
    out.push(ev(ts, ts, { k: "order", act: "A", id, side, price, size }, false, snap));
  }
  private size(p: number) { return p % 37 === 0 ? this.rng.int(60, 140) : this.rng.int(2, 14); }
  snapshot(ts: number): MarketEvent[] {
    const out = [ev(ts, ts, { k: "clear" }, false, true)], f = rnd(this.fair);
    for (let i = 1; i <= DEPTH; i++) { this.add("B", f - i, this.size(f - i), ts, out, true); this.add("A", f + i, this.size(f + i), ts, out, true); }
    out[out.length - 1].last = true; return out;
  }
  private hit(side: Side, price: number, want: number, ts: number, out: MarketEvent[]) {
    let left = want; const q = this.fifo.get(price);
    while (left > 0 && q?.length) {
      const id = q[0], o = this.book.orders.get(id); if (!o) { q.shift(); continue; }
      const size = Math.min(left, o.size), whole = size === o.size;
      out.push(ev(ts, ts, { k: "trade", price, size, agg: side === "A" ? "buy" : "sell" }, false), ev(ts, ts, { k: "fill", id, price, size }, false), ev(ts, ts, { k: "order", act: "C", id, side, price, size }, false));
      this.book.apply("C", id, side, price, size); if (whole) q.shift(); left -= size;
    }
    if (q && !q.length) this.fifo.delete(price);
  }
  /** `dt` seconds of market. */
  step(ts: number, dt: number): MarketEvent[] {
    this.regime(ts); const out: MarketEvent[] = [], k = this.book, r = this.rng; this.fair += this.drift * dt + this.sigma * Math.sqrt(dt) * r.gauss(); const f = rnd(this.fair);
    while (k.bestAsk !== undefined && k.bestAsk <= f) this.hit("A", k.bestAsk, k.level("A", k.bestAsk)!.size, ts, out);
    while (k.bestBid !== undefined && k.bestBid >= f) this.hit("B", k.bestBid, k.level("B", k.bestBid)!.size, ts, out);
    // Refill up to one tick from fair value.
    for (let p = f - 1, to = k.bestBid ?? f - 2; p > to; p--) this.add("B", p, this.size(p), ts, out);
    for (let p = f + 1, to = k.bestAsk ?? f + 2; p < to; p++) this.add("A", p, this.size(p), ts, out);
    if (r.unit() < 0.5) {
      const buy = r.unit() < 0.5 + (this.drift > 0 ? 0.08 : this.drift < 0 ? -0.08 : 0), side: Side = buy ? "A" : "B", p = buy ? k.bestAsk : k.bestBid, l = p === undefined ? undefined : k.level(side, p);
      if (l && l.size > 1) { const n = l.size - 1; this.hit(side, p!, Math.min(r.int(1, 4), n), ts, out); }
    }
    for (let i = 0; i < 3; i++) {
      const side: Side = r.unit() < 0.5 ? "B" : "A", off = r.int(1, 60), p = side === "B" ? f - off : f + off;
      if (r.unit() < 0.5) { if ((k.level(side, p)?.size ?? 0) < 30) this.add(side, p, r.int(1, 8), ts, out); continue; }
      const ids = this.fifo.get(p), id = ids?.at(-1), o = id === undefined ? undefined : k.orders.get(id);
      if (ids && ids.length > 1 && o?.side === side) { const size = o.size; out.push(ev(ts, ts, { k: "order", act: "C", id: id!, side, price: p, size }, false)); k.apply("C", id!, side, p, size); ids.pop(); }
    }
    for (let i = DEPTH - 5; i <= DEPTH; i++) { if (!k.level("B", f - i)) this.add("B", f - i, this.size(f - i), ts, out); if (!k.level("A", f + i)) this.add("A", f + i, this.size(f + i), ts, out); }
    if (!out.length) out.push(ev(ts, ts, { k: "beat" })); out[out.length - 1].last = true; return out;
  }
}

/** Demo mode. Runs only after the user asks for it. */
export class SimulatedFeed implements MarketFeed {
  private timer?: NodeJS.Timeout; private stopped = false;
  constructor(private seed = Math.floor(Date.now() / 1000)) {}
  start(sink: FeedSink) {
    sink.state({ s: "connecting" }); let ms: SimMarket[] = [];
    // Each instrument is prepared in its own turn, so the window gets its first drawing in between.
    const prepare = (i: number) => {
      if (this.stopped) return;
      if (i < SYMBOLS.length) {
        const s = SYMBOLS[i], m = new SimMarket(s, this.seed + i * 977), now = nowUs();
        sink.source(s, { provider: "محاكاة داخلية", contract: `${s}-SIM`, kind: "simulated", hasMBO: true }); sink.events(s, [ev(now, now, { k: "backfill", on: true })]);
        sink.events(s, m.history(now - 2 * DAY - 2 * HOUR, now - SEC)); sink.events(s, [...m.snapshot(nowUs()), ev(now, nowUs(), { k: "backfill", on: false })]); ms.push(m);
        this.timer = setTimeout(() => prepare(i + 1), 10); return;
      }
      sink.state({ s: "connected" }); let last = nowUs();
      this.timer = setInterval(() => { const n = nowUs(), dt = Math.min(2, (n - last) / SEC); last = n; for (const m of ms) sink.events(m.symbol, m.step(n, dt)); }, 100);
    };
    this.timer = setTimeout(() => prepare(0), 10);
  }
  stop() { this.stopped = true; clearTimeout(this.timer); clearInterval(this.timer); }
}
