import WebSocket from "ws";
import { DAY, nowUs, parseIso } from "../core/time";
import { FeedState, NewsItem } from "../core/types";
import { Json, getJson, object } from "./http";
import { NewsService, byTime } from "./officialnews";
import { NewsChannel } from "./settings";

const int = (v: unknown) => typeof v === "number" && Number.isFinite(v) ? Math.trunc(v) : undefined, str = (v: unknown) => typeof v === "string" && v ? v.slice(0, 300) : undefined;
const day = (v: unknown) => { const s = str(v); return s ? parseIso(s) : undefined; };
export function calendarItem(x: any): NewsItem | undefined {
  const id = int(x?.id), title = str(x?.title), time = day(x?.timeUtc); if (id === undefined || !title || time === undefined) return undefined;
  return { id: `c${id}`, title, country: str(x.country) ?? "", time, impact: int(x.impact) ?? 3, actual: str(x.actual), forecast: str(x.forecast), previous: str(x.previous), source: "FinancialJuice", isCalendar: true };
}
export function headlineItem(x: any): NewsItem | undefined {
  const id = int(x?.id), title = str(x?.title), time = day(x?.datePublished); if (id === undefined || !title || time === undefined) return undefined;
  return { id: `n${id}`, title, country: "", time, impact: x.breaking === true || int(x.level) === 3 ? 1 : 3, source: "FinancialJuice", isCalendar: false };
}
/** FinancialJuice News API client (account2.financialjuice.com/developers/docs). Headlines and calendar, read only. */
export class FinancialJuice implements NewsService {
  onItems?: (i: NewsItem[]) => void; onBreaking?: (i: NewsItem) => void; onState?: (s: FeedState) => void;
  private ws?: WebSocket; private timer?: NodeJS.Timeout; private attempt = 0; private stopped = false; private seq: Record<string, number> = {}; private items = new Map<string, NewsItem>();
  constructor(private key: string, private channel: NewsChannel, private base = "https://stream.financialjuice.com") {}
  start() { this.connect(); if (this.channel !== "news") void this.loadCalendar(); }
  stop() { this.stopped = true; clearTimeout(this.timer); this.ws?.terminate(); }
  private async loadCalendar() {
    const { code, body } = await getJson(`${this.base}/v1/calendar?country=US&impact=1,2`, { "X-API-Key": this.key }, 60); if (this.stopped || code !== 200 || !Array.isArray(body?.data)) return;
    for (const x of body.data) { const n = calendarItem(x); if (n) this.items.set(n.id, n); } this.publish();
  }
  private connect() {
    if (this.stopped) return; this.onState?.(this.attempt === 0 ? { s: "connecting" } : { s: "reconnecting", detail: `المحاولة ${this.attempt}` });
    const u = new URL(`${this.base.replace(/^http/, "ws")}/v1/stream`), since = Object.entries(this.seq).map(([k, v]) => `${k}:${v}`).sort().join(",");
    if (this.channel !== "both") u.searchParams.set("channel", this.channel); if (since) u.searchParams.set("since", since);
    const w = this.ws = new WebSocket(u, { headers: { "X-API-Key": this.key }, handshakeTimeout: 20_000, maxPayload: 8 << 20 }); let why = "";
    w.on("message", d => { if (w === this.ws && !this.stopped) this.message(object(d.toString())); }); w.on("error", e => { why = e.message; });
    w.on("close", code => { if (w === this.ws && !this.stopped) this.closed(code, why || "انقطع الاتصال"); });
  }
  private closed(code: number, why: string) {
    this.ws = undefined;
    // Documented as permanent until the key, plan or allow-list changes.
    if ([4001, 4002, 4003, 4030].includes(code)) return this.onState?.({ s: "failed", detail: `رفض الخادم الاتصال، الرمز ${code}` });
    this.attempt++; this.onState?.({ s: "reconnecting", detail: why }); this.timer = setTimeout(() => this.connect(), (Math.min(30, 2 ** Math.min(this.attempt, 5)) + Math.random()) * 1000);
  }
  message(m: Json | undefined) {
    if (!m) return;
    if (m.type === "hello") { this.attempt = 0; this.onState?.({ s: "connected" }); for (const [k, v] of Object.entries(m.seq ?? {})) { const n = int(v); if (this.seq[k] === undefined && n !== undefined) this.seq[k] = n; } }
    else if (m.type === "resync") { if (this.channel !== "news") void this.loadCalendar(); }
    else if (m.type === "news" || m.type === "calendar") {
      const s = int(m.seq), x = m.data, news = m.type === "news"; if (s !== undefined) this.seq[m.type] = s; if (!x || typeof x !== "object") return;
      if (m.event === "deleted") this.items.delete(`${news ? "n" : "c"}${int(x.id)}`);
      else { const n = news ? headlineItem(x) : calendarItem(x); if (n && (news || n.country === "US")) { const released = n.isCalendar && n.actual !== undefined && this.items.get(n.id)?.actual === undefined; this.items.set(n.id, n); if (n.impact === 1 && (!n.isCalendar || released)) this.onBreaking?.(n); } }
      this.publish();
    }
  }
  private publish() { const n = nowUs(); for (const [k, v] of this.items) if (v.time <= n - DAY) this.items.delete(k); this.onItems?.([...this.items.values()].sort(byTime)); }
}
