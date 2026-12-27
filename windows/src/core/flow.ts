import { MIN, SEC } from "./time";
import { Aggressor, Direction, LiquidityLevel, LiquidityState, OrderID, PressureWindow, Side, Sym, toPrice, toTicks } from "./types";

export interface Level { size: number; orders: number }
export interface Order { side: Side; price: number; size: number }
export const minKey = (m: Map<number, unknown>) => { let r: number | undefined; for (const k of m.keys()) if (r === undefined || k < r) r = k; return r; };
export const maxKey = (m: Map<number, unknown>) => { let r: number | undefined; for (const k of m.keys()) if (r === undefined || k > r) r = k; return r; };

/** Limit order book in integer ticks. Built from individual orders (MBO) or from price levels (MBP). */
export class OrderBook {
  readonly orders = new Map<OrderID, Order>(); readonly bids = new Map<number, Level>(); readonly asks = new Map<number, Level>();
  bestBid?: number; bestAsk?: number;
  /** Messages about an order the book does not know. A rising count means lost data. */ orphanCount = 0;
  get isEmpty() { return this.bids.size === 0 || this.asks.size === 0; }
  get isCrossed() { return this.bestBid !== undefined && this.bestAsk !== undefined && this.bestBid >= this.bestAsk; }
  clear() { this.orders.clear(); this.bids.clear(); this.asks.clear(); this.bestBid = this.bestAsk = undefined; this.orphanCount = 0; }
  apply(act: "A" | "M" | "C", id: OrderID, side: Side, price: number, size: number): void {
    const old = this.orders.get(id);
    if (act === "A") {
      if (old) this.change(old.side, old.price, -old.size, -1);
      if (size <= 0) { this.orders.delete(id); return; }
      this.orders.set(id, { side, price, size }); this.change(side, price, size, 1);
    } else if (act === "M") {
      if (!old) { this.orphanCount++; return this.apply("A", id, side, price, size); }
      this.change(old.side, old.price, -old.size, -1);
      if (size <= 0) { this.orders.delete(id); return; }
      this.orders.set(id, { side: old.side, price, size }); this.change(old.side, price, size, 1);
    } else {
      if (!old) { this.orphanCount++; return; }
      // `size` is the cancelled quantity; a partial cancel leaves the rest in place.
      const gone = Math.min(size, old.size); old.size -= gone;
      if (old.size === 0) { this.orders.delete(id); this.change(old.side, old.price, -gone, -1); } else this.change(old.side, old.price, -gone, 0);
    }
  }
  /** Absolute size for a price level (MBP sources). */
  set(side: Side, price: number, size: number) { this.change(side, price, size - (this.level(side, price)?.size ?? 0), 0); }
  level(side: Side, price: number) { return (side === "B" ? this.bids : this.asks).get(price); }
  private change(side: Side, price: number, dSize: number, dOrders: number) {
    const m = side === "B" ? this.bids : this.asks, l = m.get(price) ?? { size: 0, orders: 0 };
    l.size += dSize; l.orders += dOrders;
    if (l.size <= 0) {
      m.delete(price);
      if (side === "B") { if (this.bestBid === price) this.bestBid = this.nextFrom(m, price, -1); } else if (this.bestAsk === price) this.bestAsk = this.nextFrom(m, price, 1);
    } else {
      m.set(price, l);
      if (side === "B") { if (this.bestBid === undefined || price > this.bestBid) this.bestBid = price; } else if (this.bestAsk === undefined || price < this.bestAsk) this.bestAsk = price;
    }
  }
  private nextFrom(m: Map<number, Level>, price: number, step: number) {
    if (m.size === 0) return undefined;
    for (let i = 1; i <= 64; i++) if (m.has(price + i * step)) return price + i * step;
    return step < 0 ? maxKey(m) : minKey(m);
  }
}

const N = 3600;
/** Aggressive buying and selling per second, from executed trades only. */
export class PressureEngine {
  private sec = new Float64Array(N).fill(-1); private b = new Float64Array(N); private s = new Float64Array(N); private u = new Float64Array(N); private first?: number;
  add(ts: number, size: number, agg: Aggressor) {
    const s = Math.floor(ts / SEC), i = s % N; this.first ??= s;
    if (this.sec[i] !== s) { this.sec[i] = s; this.b[i] = this.s[i] = this.u[i] = 0; }
    (agg === "buy" ? this.b : agg === "sell" ? this.s : this.u)[i] += size;
  }
  private sum(from: number, to: number) { let b = 0, s = 0, u = 0; for (let x = Math.max(0, from); x < to; x++) { const i = x % N; if (this.sec[i] === x) { b += this.b[i]; s += this.s[i]; u += this.u[i]; } } return [b, s, u]; }
  /** Trailing window that ends with the current second. */
  window(minutes: number, now: number): PressureWindow {
    const end = Math.floor(now / SEC) + 1, len = minutes * 60, [buy, sell, unknown] = this.sum(end - len, end);
    const w: PressureWindow = { minutes, buy, sell, unknown, coveredSec: this.first === undefined ? 0 : Math.min(len, Math.max(0, end - this.first)) };
    if (minutes <= 30 && this.first !== undefined && this.first <= end - 2 * len) { const [pb, ps] = this.sum(end - 2 * len, end - len); if (pb + ps > 0) w.prevBuyShare = pb / (pb + ps); }
    return w;
  }
}

export interface Area { poc: number; vah: number; val: number }
/** Volume at price for the exchange day, with VWAP, POC and the 70% value area. */
export class VolumeProfileEngine {
  readonly volume = new Map<number, number>(); private pv = 0; total = 0;
  reset() { this.volume.clear(); this.pv = 0; this.total = 0; }
  add(price: number, size: number) { this.volume.set(price, (this.volume.get(price) ?? 0) + size); this.pv += price * size; this.total += size; }
  get vwap() { return this.total > 0 ? this.pv / this.total : undefined; }
  valueArea(): Area | undefined {
    if (this.total <= 0) return undefined;
    let poc = 0, max = -1; for (const [p, v] of this.volume) if (v > max || (v === max && p < poc)) { max = v; poc = p; }
    const lo = minKey(this.volume)!, hi = maxKey(this.volume)!, v = (p: number) => this.volume.get(p) ?? 0, need = Math.ceil(this.total * 0.70);
    let up = poc, dn = poc, acc = max;
    while (acc < need && (up < hi || dn > lo)) {
      const vu = up < hi ? v(up + 1) + (up + 1 < hi ? v(up + 2) : 0) : -1, vd = dn > lo ? v(dn - 1) + (dn - 1 > lo ? v(dn - 2) : 0) : -1;
      if (vu >= vd) { const s = Math.min(2, hi - up); acc += vu; up += s; } else { const s = Math.min(2, dn - lo); acc += vd; dn -= s; }
    }
    return { poc, vah: up, val: dn };
  }
}

interface T { ts: number; price: number; size: number; agg: Aggressor }
/** Heavy aggressive volume at a window extreme that fails to push price through. */
export class AbsorptionEngine {
  private q: T[] = []; private head = 0; private lastEmit = new Map<number, number>();
  add(ts: number, price: number, size: number, agg: Aggressor) { this.q.push({ ts, price, size, agg }); }
  /** `baseline` = typical volume traded at one price in one minute (median of the last 30 bars). */
  detect(now: number, windowSec: number, multiple: number, baseline?: number): { price: number; size: number; dir: Direction }[] {
    const cut = now - windowSec * SEC, q = this.q;
    while (this.head < q.length && q[this.head].ts < cut) this.head++;
    if (this.head > 4096) { q.splice(0, this.head); this.head = 0; }
    if (baseline === undefined || this.head >= q.length) return [];
    const sells = new Map<number, number>(), buys = new Map<number, number>(); let lo = Infinity, hi = -Infinity;
    for (let i = this.head; i < q.length; i++) {
      const t = q[i]; if (t.price < lo) lo = t.price; if (t.price > hi) hi = t.price;
      const m = t.agg === "sell" ? sells : t.agg === "buy" ? buys : undefined; m?.set(t.price, (m.get(t.price) ?? 0) + t.size);
    }
    const last = q[q.length - 1].price, need = Math.max(10, Math.trunc(baseline * multiple)), out: { price: number; size: number; dir: Direction }[] = [];
    for (let p = lo; p <= Math.min(lo + 1, hi); p++) { const v = sells.get(p); if (v !== undefined && v >= need && last >= p + 2) out.push({ price: p, size: v, dir: "long" }); }
    for (let p = Math.max(hi - 1, lo); p <= hi; p++) { const v = buys.get(p); if (v !== undefined && v >= need && last <= p - 2) out.push({ price: p, size: v, dir: "short" }); }
    return out.filter(e => {
      const l = this.lastEmit.get(e.price); if (l !== undefined && now - l < windowSec * SEC) return false;
      this.lastEmit.set(e.price, now);
      if (this.lastEmit.size > 500) for (const [k, t] of this.lastEmit) if (now - t >= 600 * SEC) this.lastEmit.delete(k);
      return true;
    });
  }
}

/** Resting orders that execute more than they ever displayed. */
export class IcebergEngine {
  private byOrder = new Map<OrderID, { executed: number; maxShown: number; reported: boolean }>();
  private byLevel = new Map<number, { executed: number; maxShown: number; since: number; reported: boolean }>();
  clear() { this.byOrder.clear(); this.byLevel.clear(); }
  /** MBO: the same exchange order fills for more than its largest displayed size. Observed, not inferred. */
  fill(id: OrderID, size: number, o?: Order) {
    if (!o) return undefined;
    let s = this.byOrder.get(id); if (!s) this.byOrder.set(id, s = { executed: 0, maxShown: o.size, reported: false });
    s.maxShown = Math.max(s.maxShown, o.size); s.executed += size;
    const hit = s.executed > s.maxShown && !s.reported; if (hit) s.reported = true;
    if (this.byOrder.size > 50_000) this.byOrder.clear();
    return hit ? { shown: s.maxShown, executed: s.executed, side: o.side, price: o.price } : undefined;
  }
  remove(id: OrderID) { this.byOrder.delete(id); }
  /** MBP: executions at a level exceed twice the largest size it displayed while the level is still there. An estimate. */
  levelTrade(ts: number, price: number, size: number, shown: number) {
    let s = this.byLevel.get(price);
    if (!s || ts - s.since > MIN) this.byLevel.set(price, s = { executed: 0, maxShown: shown, since: ts, reported: false });
    s.executed += size; s.maxShown = Math.max(s.maxShown, shown);
    const hit = !s.reported && shown > 0 && s.maxShown >= 5 && s.executed > 2 * s.maxShown; if (hit) s.reported = true;
    if (this.byLevel.size > 5000) for (const [k, v] of this.byLevel) if (ts - v.since >= 2 * MIN) this.byLevel.delete(k);
    return hit ? { shown: s.maxShown, executed: s.executed } : undefined;
  }
}

/** The k largest levels in one pass. Ties go to the price closest to `near`. */
export function largest(levels: Map<number, Level>, k: number, near: number): [number, Level][] {
  const a: [number, Level][] = [];
  const before = (x: [number, Level], y: [number, Level]) => { if (x[1].size !== y[1].size) return x[1].size > y[1].size; const dx = Math.abs(x[0] - near), dy = Math.abs(y[0] - near); return dx === dy ? x[0] < y[0] : dx < dy; };
  for (const e of levels) {
    if (a.length === k && !before(e, a[k - 1])) continue;
    let i = a.length; while (i > 0 && before(e, a[i - 1])) i--;
    a.splice(i, 0, e); if (a.length > k) a.pop();
  }
  return a;
}
type Hist = { sec: number; size: number }[];
const COMPARE = 30;
/** Strongest resting levels, over the whole book the source delivers. No fixed price range. */
export class LiquidityEngine {
  private hist: Record<Side, Map<number, Hist>> = { B: new Map(), A: new Map() }; private executed = new Map<number, Hist>();
  clear() { this.hist.B.clear(); this.hist.A.clear(); }
  trade(ts: number, price: number, size: number) { const h = this.executed.get(price), x = { sec: Math.floor(ts / SEC), size }; if (h) h.push(x); else this.executed.set(price, [x]); }
  sample(book: OrderBook, now: number) {
    const sec = Math.floor(now / SEC);
    for (const side of ["B", "A"] as Side[]) {
      const m = this.hist[side];
      // The largest levels, plus every level already tracked, so that a pulled level is seen shrinking.
      for (const [p, l] of largest(side === "B" ? book.bids : book.asks, 40, 0)) { const h = m.get(p); if (h) h.push({ sec, size: l.size }); else m.set(p, [{ sec, size: l.size }]); }
      for (const [p, h0] of m) {
        let h = h0;
        if (h[h.length - 1].sec !== sec) h.push({ sec, size: book.level(side, p)?.size ?? 0 });
        if (sec - h[0].sec > COMPARE + 15) h = h.filter(x => sec - x.sec <= COMPARE + 5);
        if (h.every(x => x.size === 0)) m.delete(p); else m.set(p, h);
      }
    }
    if (sec % 15 === 0) for (const [p, v] of this.executed) { const f = v.filter(x => sec - x.sec <= COMPARE); if (f.length) this.executed.set(p, f); else this.executed.delete(p); }
  }
  private state(side: Side, price: number, size: number, now: number): LiquidityState {
    const sec = Math.floor(now / SEC), old = this.hist[side].get(price)?.findLast(x => sec - x.sec >= COMPARE);
    if (!old || old.size <= 0) return "new";
    const r = size / old.size;
    if (r > 1.2) return "growing";
    if (r < 0.8) { let ex = 0; for (const x of this.executed.get(price) ?? []) if (sec - x.sec <= COMPARE) ex += x.size; return ex >= 0.5 * (old.size - size) ? "filling" : "pulling"; }
    return "stable";
  }
  strongest(book: OrderBook, side: Side, symbol: Sym, reference: number, now: number, separation: number, count = 3): LiquidityLevel[] {
    // Each pick can exclude at most 2*separation-2 neighbours, so this many candidates always suffice.
    const need = (count - 1) * (2 * separation - 1) + 1, picked: [number, Level][] = [];
    for (const e of largest(side === "B" ? book.bids : book.asks, need, toTicks(symbol, reference))) {
      if (picked.some(x => Math.abs(x[0] - e[0]) < separation)) continue;
      picked.push(e); if (picked.length === count) break;
    }
    return picked.sort((a, b) => b[0] - a[0]).map(([p, l]) => ({ side, price: toPrice(symbol, p), size: l.size, orders: l.orders, distance: toPrice(symbol, p) - reference, state: this.state(side, p, l.size, now) }));
  }
}
