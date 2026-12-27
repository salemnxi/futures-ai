import { Aggressor, MarketEvent, OrderID, Side, Sym, ev, Kind } from "./types";

/** Decoder for Databento Binary Encoding, versions 2 and 3 (record layouts from github.com/databento/dbn). */
export type DBNRecord =
  | { r: "mbo"; id: OrderID; price?: number; size: number; flags: number; action: number; side: number; ts: number; recv: number }
  | { r: "trade"; price?: number; size: number; side: number; flags: number; ts: number; recv: number }
  | { r: "ohlcv"; close?: number; ts: number } | { r: "settlement"; price?: number; ts: number } | { r: "mapping"; input: string; output: string } | { r: "system"; text: string } | { r: "error"; text: string };
const c = (s: string) => s.charCodeAt(0);
const TWO32 = 2 ** 32;
/** Nanoseconds to whole microseconds without losing precision on the way. */
function us(b: DataView, o: number): number { const lo = b.getUint32(o, true), hi = b.getUint32(o + 4, true), q = Math.floor(hi / 1000); return q * TWO32 + Math.floor(((hi - q * 1000) * TWO32 + lo) / 1000); }
/** Fixed point price in 1e-9 units, exact below 9 million. undefined when the source sent none. */
function price(b: DataView, o: number): number | undefined { const lo = b.getUint32(o, true), hi = b.getInt32(o + 4, true); return hi === 0x7fffffff && lo === 0xffffffff ? undefined : hi * TWO32 + lo; }
function orderID(b: DataView, o: number): OrderID { const n = b.getUint32(o + 4, true) * TWO32 + b.getUint32(o, true); return n <= Number.MAX_SAFE_INTEGER ? n : b.getBigUint64(o, true).toString(); }

export class DBNDecoder {
  private buf = Buffer.alloc(0); private gotMeta = false;
  /** Calls `body(instrumentID, record)` for each complete record. Incomplete data waits for the next call. */
  feed(d: Uint8Array, body: (inst: number, r: DBNRecord) => void) {
    const buf = this.buf.length ? Buffer.concat([this.buf, d]) : Buffer.from(d.buffer, d.byteOffset, d.byteLength); let pos = 0;
    const keep = () => { this.buf = Buffer.from(buf.subarray(pos)); };
    if (!this.gotMeta) {
      if (buf.length < 8) return keep();
      if (buf.toString("latin1", 0, 3) !== "DBN") throw new Error("الملف ليس بصيغة DBN (إن كان مضغوطاً zst فاطلبه من Databento بدون ضغط)");
      if (buf[3] !== 2 && buf[3] !== 3) throw new Error(`إصدار DBN غير مدعوم: ${buf[3]}`);
      const len = buf.readUInt32LE(4); if (len >= 64 << 20) throw new Error("سجل DBN تالف");
      if (buf.length < 8 + len) return keep();
      pos = 8 + len; this.gotMeta = true;
    }
    const v = new DataView(buf.buffer, buf.byteOffset, buf.byteLength), str = (o: number, n: number) => { const z = buf.indexOf(0, o); return buf.toString("utf8", o, z < 0 || z > o + n ? o + n : z); };
    while (buf.length - pos >= 16) {
      const p = pos, n = buf[p] * 4, t = buf[p + 1]; if (n < 16) throw new Error("سجل DBN تالف"); if (buf.length - p < n) break;
      let r: DBNRecord | undefined; const ts = us(v, p + 8);
      if (t === 0xa0 && n >= 56) r = { r: "mbo", id: orderID(v, p + 16), price: price(v, p + 24), size: v.getUint32(p + 32, true), flags: buf[p + 36], action: buf[p + 38], side: buf[p + 39], ts, recv: us(v, p + 40) };
      else if (t === 0 && n >= 48) { if (buf[p + 28] === c("T")) r = { r: "trade", price: price(v, p + 16), size: v.getUint32(p + 24, true), side: buf[p + 29], flags: buf[p + 30], ts, recv: us(v, p + 32) }; }
      else if (t >= 0x20 && t <= 0x23 && n >= 56) r = { r: "ohlcv", close: price(v, p + 40), ts };
      // Offset of stat_type differs between v2 (i32 quantity) and v3 (i64 quantity).
      else if (t === 0x18 && n >= 64) { if (v.getUint16(p + (n >= 80 ? 56 : 52), true) === 3) r = { r: "settlement", price: price(v, p + 32), ts }; }
      else if (t === 0x16 && n >= 176) r = { r: "mapping", input: str(p + 17, 71), output: str(p + 89, 71) };
      else if (t === 0x15) r = { r: "error", text: str(p + 16, n >= 320 ? 302 : n - 16) };
      else if (t === 0x17) r = { r: "system", text: str(p + 16, n >= 320 ? 303 : n - 16) };
      pos += n; if (r) body(v.getUint32(p + 4, true), r);
    }
    keep();
  }
}

/** Turns DBN records into market events for one instrument. */
export class DBNConverter {
  rejected = 0; private tick: number;
  /** tradesFromMBO: live sessions take trades from the trades schema; files that only hold MBO take them from there. */
  constructor(symbol: Sym, private tradesFromMBO: boolean) { this.tick = symbol === "GC" ? 100_000_000 : 250_000_000; }
  /** Off-tick prices are rejected, not rounded. */
  private price(p?: number): number | undefined { if (p === undefined) return undefined; if (p % this.tick !== 0) { this.rejected++; return undefined; } return p / this.tick; }
  convert(r: DBNRecord, received?: number): MarketEvent | undefined {
    const agg = (s: number): Aggressor => s === c("B") ? "buy" : s === c("A") ? "sell" : "unknown";
    if (r.r === "trade") { const price = this.price(r.price); return price === undefined ? undefined : ev(r.ts, received ?? r.recv, { k: "trade", price, size: r.size, agg: agg(r.side) }, (r.flags & 0x80) !== 0); }
    if (r.r === "settlement") { const price = this.price(r.price); return price === undefined ? undefined : ev(r.ts, received ?? r.ts, { k: "settlement", price }); }
    if (r.r !== "mbo") return undefined;
    const E = (k: Kind) => ev(r.ts, received ?? r.recv, k, (r.flags & 0x80) !== 0, (r.flags & 0x20) !== 0), side: Side = r.side === c("B") ? "B" : "A", a = r.action, { id, size } = r;
    if (r.flags & 0x04) return E({ k: "gap", why: "فجوة في قناة البورصة" });
    if (a === c("R")) return E({ k: "clear" });
    if (a === c("C")) return E({ k: "order", act: "C", id, side, price: this.price(r.price) ?? 0, size });
    if (a === c("T") && !this.tradesFromMBO) return undefined;
    if (a !== c("A") && a !== c("M") && a !== c("F") && a !== c("T")) return undefined;
    const price = this.price(r.price); if (price === undefined) return undefined;
    return a === c("F") ? E({ k: "fill", id, price, size }) : a === c("T") ? E({ k: "trade", price, size, agg: agg(r.side) }) : E({ k: "order", act: a === c("A") ? "A" : "M", id, side, price, size });
  }
}
