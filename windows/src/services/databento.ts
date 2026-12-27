import { createHash } from "node:crypto";
import { Socket, connect } from "node:net";
import { DBNConverter, DBNDecoder } from "../core/dbn";
import { CME, isTrading } from "../core/sessions";
import { HOUR, MIN, SEC, nowUs } from "../core/time";
import { FeedSink, MarketEvent, MarketFeed, SYMBOLS, Sym, ev } from "../core/types";

export const OPTIONS = {
  host: "glbx-mdp3.lsg.databento.com", port: 13000, dataset: "GLBX.MDP3",
  /** Volume-ranked continuous symbols: the front month by volume, chosen by the provider when a session starts. */ symbols: { GC: "GC.v.0", NQ: "NQ.v.0" } as Record<Sym, string>,
  /** CME-listed proxies: silver, S&P 500, 10-year note, 30-day fed funds. */ related: ["SI.v.0", "ES.v.0", "ZN.v.0", "ZQ.v.0"], mbo: true, backfillHours: 23.5,
};
export const authLine = (challenge: string, key: string, dataset: string) =>
  `auth=${createHash("sha256").update(`${challenge}|${key}`).digest("hex")}-${key.slice(-5)}|dataset=${dataset}|encoding=dbn|compression=none|ts_out=0|client=FuturesAI 1.0|heartbeat_interval_s=10\n`;

/** Read-only market data from Databento's live gateway (Raw API over TCP). There is no order entry in this protocol.
 *  Protocol reference: databento.com/docs/api-reference-live */
export class DatabentoFeed implements MarketFeed {
  private sock?: Socket; private sink?: FeedSink; private stopped = true; private attempt = 0; private watchdog?: NodeJS.Timeout; private again?: NodeJS.Timeout;
  // Per session state
  private text = Buffer.alloc(0); private phase: "cram" | "auth" | "binary" = "cram"; private decoder = new DBNDecoder(); private conv!: Record<Sym, DBNConverter>; private inst = new Map<number, Sym>(); private related = new Map<number, string>();
  private filling: Record<Sym, boolean> = { GC: true, NQ: true }; private lastTrade: Partial<Record<Sym, number>> = {}; private lastBytes = 0; private began = 0;
  private opt: typeof OPTIONS;
  constructor(private key: string, options: Partial<typeof OPTIONS> = {}) { this.opt = { ...OPTIONS, ...options }; }
  start(sink: FeedSink) { this.sink = sink; this.stopped = false; this.attempt = 0; this.connect(); }
  stop() { this.stopped = true; this.end(); }
  private end() { clearInterval(this.watchdog); clearTimeout(this.again); const s = this.sock; this.sock = undefined; s?.destroy(); }
  private connect() {
    if (this.stopped) return;
    this.text = Buffer.alloc(0); this.phase = "cram"; this.decoder = new DBNDecoder(); this.inst.clear(); this.related.clear(); this.lastTrade = {}; this.filling = { GC: true, NQ: true }; this.conv = { GC: new DBNConverter("GC", false), NQ: new DBNConverter("NQ", false) };
    this.sink?.state(this.attempt === 0 ? { s: "connecting" } : { s: "reconnecting", detail: `المحاولة ${this.attempt}` });
    const s = this.sock = connect({ host: this.opt.host, port: this.opt.port, noDelay: true, keepAlive: true }), mine = (f: (x: any) => void) => (x: any) => { if (s === this.sock) f(x); }; this.lastBytes = nowUs();
    s.on("data", mine((d: Buffer) => { this.lastBytes = nowUs(); this.handle(d, s); })); s.on("error", mine((e: Error) => this.retry(e.message))); s.on("close", mine(() => this.retry("أغلق الخادم الاتصال")));
    this.watchdog = setInterval(() => this.watch(), 5000);
  }
  private watch() {
    const n = nowUs();
    // Heartbeats are requested every 10 s, so 30 s of silence is a dead link. Before the first answer 10 s is enough.
    if (n - this.lastBytes > (this.phase === "cram" ? 10 : 30) * SEC) return this.retry("لا توجد استجابة من الخادم"); if (this.phase !== "binary") return;
    // Catch-up trades arrive continuously; five quiet seconds after the last one means the replay ended.
    for (const s of SYMBOLS) { const l = this.lastTrade[s]; if (this.filling[s] && l !== undefined && n - l > 5 * SEC) { this.filling[s] = false; this.sink?.events(s, [ev(n, n, { k: "backfill", on: false })]); } }
    // Continuous symbols are not remapped inside a session, so reconnect once per exchange day after the daily break.
    if (n - this.began > HOUR && CME.state(n).s === "dailyBreak" && isTrading(CME.state(n + MIN))) { this.attempt = 0; this.retry("تجديد يومي للعقد"); }
  }
  private retry(why: string) {
    if (this.stopped) return; this.end(); this.attempt++; this.sink?.state({ s: "reconnecting", detail: why }); const n = nowUs();
    for (const s of SYMBOLS) this.sink?.events(s, [ev(n, 0, { k: "gap", why })]);
    this.again = setTimeout(() => this.connect(), Math.min(60, 2 ** Math.min(this.attempt, 6)) * (0.8 + 0.4 * Math.random()) * 1000);
  }
  private handle(d: Buffer, sock: Socket) {
    if (this.phase === "binary") return this.binary(d); this.text = Buffer.concat([this.text, d]);
    for (let nl; this.phase !== ("binary" as string) && (nl = this.text.indexOf(10)) >= 0;) {
      const line = this.text.toString("utf8", 0, nl); this.text = this.text.subarray(nl + 1);
      if (this.phase === "cram") { if (line.startsWith("cram=")) { sock.write(authLine(line.slice(5), this.key, this.opt.dataset)); this.phase = "auth"; } continue; }
      const f = new Map(line.split("|").map(p => { const i = p.indexOf("="); return [p.slice(0, i), p.slice(i + 1)] as [string, string]; }));
      // A rejected key will not fix itself: stop instead of hammering the gateway.
      if (f.get("success") !== "1") { this.stopped = true; this.end(); return this.sink?.state({ s: "failed", detail: f.get("error") ?? "رُفض المفتاح" }); }
      this.subscribe(sock); this.phase = "binary"; this.began = nowUs(); this.attempt = 0; this.sink?.state({ s: "connected" });
      for (const s of SYMBOLS) this.sink?.events(s, [ev(0, this.began, { k: "backfill", on: true }), ev(0, this.began, { k: "clear" })]);
    }
    if (this.phase === ("binary" as string) && this.text.length) { const rest = this.text; this.text = Buffer.alloc(0); this.binary(rest); }
  }
  private subscribe(sock: Socket) {
    const o = this.opt, main = SYMBOLS.map(s => o.symbols[s]).join(","), start = nowUs() - Math.trunc(o.backfillHours * 3600) * SEC;
    const sub = (schema: string, syms: string, snapshot = false, from?: number) => sock.write(`schema=${schema}|stype_in=continuous|symbols=${syms}|snapshot=${snapshot ? 1 : 0}|is_last=1${from === undefined ? "" : `|start=${from}000`}\n`);
    sub("trades", main, false, start); sub("statistics", main, false, start); if (o.mbo) sub("mbo", main, true); if (o.related.length) sub("ohlcv-1m", o.related.join(","), false, nowUs() - 3 * HOUR); sock.write("start_session\n");
  }
  private binary(d: Buffer) {
    const n = nowUs(), out: Record<Sym, MarketEvent[]> = { GC: [], NQ: [] }; let fatal: string | undefined;
    try {
      this.decoder.feed(d, (id, r) => {
        if (r.r === "mapping") { const s = SYMBOLS.find(x => this.opt.symbols[x] === r.input); if (s) { this.inst.set(id, s); this.sink?.source(s, { provider: "Databento", contract: r.output, kind: "live", hasMBO: this.opt.mbo }); } else if (this.opt.related.includes(r.input)) this.related.set(id, r.output); }
        else if (r.r === "ohlcv") { const name = this.related.get(id); if (name && r.close !== undefined) this.sink?.related(name, r.close / 1e9, r.ts); }
        else if (r.r === "error") fatal = r.text; else if (r.r === "system") for (const s of SYMBOLS) out[s].push(ev(0, n, { k: "beat" }));
        else {
          const s = this.inst.get(id), e = s && this.conv[s].convert(r, n); if (!s || !e) return;
          if (e.k === "trade") { this.lastTrade[s] = n; if (this.filling[s] && n - e.ts < 5 * SEC) { this.filling[s] = false; out[s].push(ev(e.ts, n, { k: "backfill", on: false })); } }
          out[s].push(e);
        }
      });
    } catch (e) { return this.retry((e as Error).message); }
    for (const s of SYMBOLS) if (out[s].length) this.sink?.events(s, out[s]); if (fatal) this.retry(fatal);
  }
}
