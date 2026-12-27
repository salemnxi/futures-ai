import { randomBytes, timingSafeEqual } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { AddressInfo } from "node:net";
import { WebSocket, WebSocketServer } from "ws";
import { MIN, nowUs } from "../core/time";
import { FeedSink, INST, Kind, MarketEvent, MarketFeed, OrderID, Side, Sym, ev, exactTicks } from "../core/types";
import { AppPaths } from "./paths";
import { DEFAULT_PORT } from "./settings";

/** Random per-installation token. The add-ons read it from a file inside this Windows user's own profile. */
export function loadToken(): string {
  AppPaths.ensure(); try { const t = readFileSync(AppPaths.bridgeToken, "utf8"); if (/^[0-9a-f]{64}$/.test(t)) return t; } catch { /* first run */ }
  const t = randomBytes(32).toString("hex"); writeFileSync(AppPaths.bridgeToken, t, { mode: 0o600 }); return t;
}
/** Ids are compared exactly: large ones stay text. */
function orderID(v: unknown): OrderID | undefined { if (typeof v === "number") return Number.isInteger(v) && v >= 0 ? v : undefined; if (typeof v !== "string" || !v) return undefined; return /^(0|[1-9]\d{0,15})$/.test(v) && Number.isSafeInteger(+v) ? +v : v; }
export function parseEvent(e: any, s: Sym, recv: number, snapshot: boolean): MarketEvent | undefined {
  if (!Array.isArray(e) || e.length < 2 || typeof e[1] !== "number") return undefined; const ts = Math.floor(e[1] / 1000); if (!(ts > 0) || ts >= recv + MIN) return undefined;
  const px = (i: number) => typeof e[i] === "number" ? exactTicks(s, e[i]) : undefined, sz = (i: number) => typeof e[i] === "number" && e[i] >= 0 && e[i] < 10_000_000 ? Math.trunc(e[i]) : undefined, side = (i: number): Side | undefined => e[i] === "B" || e[i] === "A" ? e[i] : undefined;
  const E = (k: Kind, last = true, snap = false) => ev(ts, recv, k, last, snap);
  switch (e[0]) {
    case "t": { const price = px(2), size = sz(3); return price === undefined || !size || typeof e[4] !== "string" ? undefined : E({ k: "trade", price, size, agg: e[4] === "B" ? "buy" : e[4] === "S" ? "sell" : "unknown" }); }
    case "o": { const act = e[2], id = orderID(e[3]), sd = side(4), price = px(5), size = sz(6); return (act !== "A" && act !== "M" && act !== "C") || id === undefined || !sd || price === undefined || size === undefined ? undefined : E({ k: "order", act, id, side: sd, price, size }, !snapshot, snapshot); }
    case "f": { const id = orderID(e[2]), price = px(3), size = sz(4); return id === undefined || price === undefined || size === undefined ? undefined : E({ k: "fill", id, price, size }); }
    case "d": { const sd = side(2), price = px(3), size = sz(4); return !sd || price === undefined || size === undefined ? undefined : E({ k: "level", side: sd, price, size }, !snapshot, snapshot); }
    case "r": return E({ k: "clear" });
    case "s": return E({ k: "beat" }, true, true);
    case "h": return E({ k: "beat" });
    default: return undefined;
  }
}
/** Reads the message again with order ids above 2^53 as text, so two orders never share a rounded id. */
const exactIds = (text: string) => JSON.parse(text, ((k: string, v: unknown, c?: { source: string }) => (k === "2" || k === "3") && typeof v === "number" && Number.isInteger(v) && !Number.isSafeInteger(v) && c?.source ? c.source : v) as (k: string, v: any) => any);
function read(text: string): any {
  try { const m = JSON.parse(text); return Array.isArray(m?.events) && m.events.some((e: any) => Array.isArray(e) && ((e[0] === "o" && e[3] > Number.MAX_SAFE_INTEGER && typeof e[3] === "number") || (e[0] === "f" && e[2] > Number.MAX_SAFE_INTEGER && typeof e[2] === "number"))) ? exactIds(text) : m; } catch { return undefined; }
}
interface Client { ws: WebSocket; symbol?: Sym; seq: number; rejected: number; snapshotDone: boolean }

/** Local WebSocket endpoint for the Bookmap and ATAS add-ons. Listens on 127.0.0.1 only and needs a token.
 *  It accepts market data messages and nothing else; there is no message that could reach a trading platform.
 *
 *  Client messages (JSON text frames):
 *    {"type":"hello","token":"…","source":"Bookmap","symbol":"GC","contract":"GCG7","tick":0.1,"delayed":false,"mbo":true}
 *    {"type":"batch","seq":12,"events":[["t",ts,price,size,"B"],["o",ts,"A",id,"B",price,size],["f",ts,id,price,size],["d",ts,"A",price,size],["r",ts],["s",ts],["h",ts]]}
 *  ts = exchange time in ns UTC. t: trade with aggressor B/S/N. o: order Add/Modify/Cancel. d: absolute level size. r: clear book. s: snapshot complete. h: heartbeat. */
export class BridgeServer implements MarketFeed {
  onLog?: (m: string) => void; private server?: WebSocketServer; private sink?: FeedSink; private clients = new Set<Client>();
  constructor(private port = DEFAULT_PORT, private token: string) {}
  get address() { return this.server?.address() as AddressInfo | undefined; }
  start(sink: FeedSink) {
    this.sink = sink;
    // Browsers always send Origin. No add-on does, so a web page cannot use this port.
    const s = this.server = new WebSocketServer({ host: "127.0.0.1", port: this.port, maxPayload: 8 << 20, perMessageDeflate: false, verifyClient: (i: { req: { headers: Record<string, unknown> } }) => i.req.headers.origin === undefined });
    s.on("listening", () => this.sink?.state({ s: "reconnecting", detail: "بانتظار الإضافة" })); s.on("connection", w => this.accept(w));
    s.on("error", e => this.sink?.state({ s: "failed", detail: (e as NodeJS.ErrnoException).code === "EADDRINUSE" ? `المنفذ ${this.port} يستخدمه برنامج آخر. غيّره من الإعدادات.` : e.message }));
  }
  stop() { this.sink = undefined; for (const c of this.clients) c.ws.terminate(); this.clients.clear(); this.server?.close(); this.server = undefined; }
  private accept(ws: WebSocket) {
    if (this.clients.size >= 8) return ws.terminate(); const c: Client = { ws, seq: -1, rejected: 0, snapshotDone: false }; this.clients.add(c);
    ws.on("message", d => { if (this.clients.has(c) && !this.handle(d.toString(), c)) this.drop(c); }); ws.on("close", () => this.drop(c)); ws.on("error", () => this.drop(c));
    setTimeout(() => { if (!c.symbol) this.drop(c); }, 5000).unref();
  }
  private drop(c: Client) {
    if (!this.clients.delete(c)) return; c.ws.terminate();
    if (c.symbol) { const n = nowUs(); this.sink?.events(c.symbol, [ev(n, 0, { k: "gap", why: "انفصلت الإضافة" })]); }
    if (![...this.clients].some(x => x.symbol)) this.sink?.state({ s: "reconnecting", detail: "بانتظار الإضافة" });
  }
  private same(t: unknown) { const a = Buffer.from(typeof t === "string" ? t : ""), b = Buffer.from(this.token); return a.length === b.length && timingSafeEqual(a, b); }
  private handle(text: string, c: Client): boolean {
    const m = read(text); if (!m || typeof m !== "object") return false;
    if (!c.symbol) {
      if (m.type !== "hello" || !this.same(m.token)) { this.onLog?.("الجسر: رُفض اتصال دون رمز صحيح"); return false; }
      const s: Sym | undefined = m.symbol === "GC" || m.symbol === "NQ" ? m.symbol : undefined; if (!s || typeof m.tick !== "number" || Math.abs(m.tick - INST[s].tickSize) >= 1e-9) { this.onLog?.("الجسر: الرمز أو حجم التك غير متطابق"); return false; }
      if ([...this.clients].some(x => x.symbol === s)) { this.onLog?.("الجسر: يوجد مصدر آخر للأداة نفسها"); return false; }
      const text = (v: unknown, d: string) => (typeof v === "string" ? v : d).slice(0, 40); c.symbol = s;
      this.sink?.source(s, { provider: text(m.source, "إضافة"), contract: text(m.contract, "غير محدد"), kind: m.delayed === true ? "delayed" : "live", hasMBO: m.mbo === true }); this.sink?.events(s, [ev(0, nowUs(), { k: "clear" })]); this.sink?.state({ s: "connected" }); return true;
    }
    if (m.type !== "batch" || !Array.isArray(m.events)) return false;
    const n = nowUs(), out: MarketEvent[] = [];
    if (Number.isInteger(m.seq)) { if (c.seq >= 0 && m.seq !== c.seq + 1) out.push(ev(n, n, { k: "gap", why: `قفز التسلسل من ${c.seq} إلى ${m.seq}` })); c.seq = m.seq; }
    const before = c.rejected; for (const e of m.events) { const x = parseEvent(e, c.symbol, n, !c.snapshotDone); if (!x) { c.rejected++; continue; } out.push(x); if (x.snap && x.last) c.snapshotDone = true; }
    if (c.rejected > before && Math.ceil(c.rejected / 100) > Math.ceil(before / 100)) this.onLog?.(`الجسر: رسائل مرفوضة ${c.rejected}`);
    this.sink?.events(c.symbol, out); return true;
  }
}
