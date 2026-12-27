import { join } from "node:path";
import { MarketEngine } from "../core/engine";
import { IntermarketEngine } from "../core/intermarket";
import { CME, isTrading } from "../core/sessions";
import { SimulatedFeed } from "../core/sim";
import { Fmt, MIN, SEC, nowUs } from "../core/time";
import { AlertEvent, FeedState, INST, MarketEvent, MarketFeed, MarketSnapshot, NewsItem, SYMBOLS, SourceInfo, Sym, ev, feedAr } from "../core/types";
import { AlertGate } from "./alertgate";
import { BridgeServer, loadToken } from "./bridge";
import { ClaudeClient } from "./claude";
import { DatabentoFeed } from "./databento";
import { FinancialJuice } from "./financialjuice";
import { FreeLevels, FreeQuote, FreeQuotes } from "./freequotes";
import { NewsService, OfficialNews } from "./officialnews";
import { AppPaths, writeAtomic } from "./paths";
import { SecretID, Secrets } from "./secrets";
import { AppSettings, sourceAr } from "./settings";
import { Store } from "./store";

type PerSym<T> = Partial<Record<Sym, T>>;
export interface Output { markets: Record<Sym, MarketSnapshot>; feed: FeedState; news: NewsItem[]; newsState: FeedState; explanations: Record<string, string>; free: PerSym<FreeQuote>; freeErrors: PerSym<string>; freeLevels: PerSym<FreeLevels> }
export interface StateFile { mode: string; feed: string; generatedAt: number; markets: MarketSnapshot[]; news: NewsItem[]; freeQuotes?: FreeQuote[] }
const good = (s: FeedState) => s.s === "connected" || s.s === "connecting", line = (s: FeedState) => feedAr[s.s] + (s.detail ? `: ${s.detail}` : "");

/** Owns the feed, the two engines and the background services. Runs in its own process, so a busy market never freezes the window. */
export class Hub {
  onOutput?: (o: Output) => void; onNotify?: (a: AlertEvent) => void; store?: Store;
  private feed?: MarketFeed; private engines!: Record<Sym, MarketEngine>; private gate = new AlertGate(); private news?: NewsService; private free?: FreeQuotes; private claude?: ClaudeClient; private inter = new IntermarketEngine(); private timer?: NodeJS.Timeout;
  private quotes: PerSym<FreeQuote> = {}; private quoteErrors: PerSym<string> = {}; private freeLevels: PerSym<FreeLevels> = {}; private newsItems: NewsItem[] = []; private newsState: FeedState = { s: "idle" }; private feedState: FeedState = { s: "idle" };
  private tick = 0; private wasOK: PerSym<boolean> = {}; private generation = 0; private explained: Record<string, string> = {}; private claudeBusy = false; private lastClaude = 0;
  constructor(public settings: AppSettings, private secret: (id: SecretID) => string | undefined = Secrets.get) {}

  private newEngine(s: Sym): MarketEngine {
    const e = new MarketEngine(s, this.settings.configs[s], this.settings.sessions); e.onScenario = x => this.store?.saveScenario(x); e.onAlert = a => this.alert(a); e.onLog = m => this.store?.log("info", "engine", m);
    if (this.settings.source !== "demo") { e.news = this.newsItems; e.newsConnected = this.newsState.s === "connected"; } return e;
  }
  start() {
    const gen = ++this.generation, src = this.settings.source, live = <A extends unknown[]>(f: (...a: A) => void) => (...a: A) => { if (gen === this.generation) f(...a); };
    this.gate = new AlertGate(this.settings.alerts); this.inter = new IntermarketEngine(); this.wasOK = {}; this.explained = {}; this.newsItems = []; this.newsState = { s: "idle" }; this.engines = { GC: this.newEngine("GC"), NQ: this.newEngine("NQ") };
    // The log is optional: without it (disk full, file locked) the prices still show.
    let noStore: string | undefined; try { AppPaths.ensure(); this.store = new Store(join(AppPaths.root, src === "demo" ? "demo.sqlite" : "live.sqlite")); } catch (e) { this.store = undefined; noStore = (e as Error).message; }
    if (noStore) console.error("store:", noStore); this.store?.log("info", "app", `بدء التشغيل: ${sourceAr[src]}`);
    if (src === "free") {
      // Reference prices only: they are shown, never analysed, so the engines stay empty.
      const f = this.free = new FreeQuotes(this.secret("twelveData"), this.secret("goldAPI"));
      f.onLevels = live(l => { this.freeLevels[l.symbol] = l; }); f.onQuote = live(q => { this.quotes[q.symbol] = q; delete this.quoteErrors[q.symbol]; }); f.onError = live((s, m) => { if (this.quoteErrors[s] !== m) { this.quoteErrors[s] = m; this.store?.log("warn", "free", `${s}: ${m}`); } });
      f.start(); this.feedState = { s: "connected" };
    } else if (src === "demo") this.feed = new SimulatedFeed();
    else if (src === "databento") { const k = this.secret("databento"); if (k) this.feed = new DatabentoFeed(k); else this.feedState = { s: "failed", detail: "أضف مفتاح Databento في الإعدادات" }; }
    else if (src === "bridge") try { const b = new BridgeServer(this.settings.bridgePort, loadToken()); b.onLog = live(m => this.store?.log("warn", "bridge", m)); this.feed = b; } catch { this.feedState = { s: "failed", detail: "تعذر إنشاء رمز الجسر" }; }
    this.feed?.start({ events: live((s, e) => this.receive(s, e)), source: live((s, i) => this.source(s, i)), related: live((n, c, t) => this.inter.add(n, c, t)),
      state: live(s => { if (s.s === this.feedState.s && s.detail === this.feedState.detail) return; this.feedState = s; this.store?.log(good(s) ? "info" : "warn", "feed", line(s)); }) });
    // The calendar is real in every mode, but simulated prices are never analysed against it.
    const analyse = src !== "demo", k = this.settings.newsSource === "official" ? "" : this.secret("financialJuice"), n = this.settings.newsSource === "official" ? new OfficialNews() : k ? new FinancialJuice(k, this.settings.newsChannel) : undefined;
    if (n) {
      n.onItems = live(i => { this.newsItems = i; if (analyse) for (const s of SYMBOLS) this.engines[s].news = i; });
      n.onState = live(s => { if (s.s === this.newsState.s && s.detail === this.newsState.detail) return; this.newsState = s; if (analyse) for (const x of SYMBOLS) this.engines[x].newsConnected = s.s === "connected"; this.store?.log(good(s) ? "info" : "warn", "news", `الأخبار: ${line(s)}`); });
      n.onBreaking = live(i => { if (analyse) this.alert({ kind: "news", key: i.id, title: "خبر مهم", body: i.title + (i.actual ? `، الفعلي ${i.actual}` : ""), ts: nowUs() }); }); this.news = n; n.start();
    } else this.newsState = { s: "failed", detail: "أضف مفتاح FinancialJuice في الإعدادات" };
    const c = this.settings.claudeEnabled ? this.secret("anthropic") : undefined; this.claude = c ? new ClaudeClient(c) : undefined;
    this.tick = 0; this.timer = setInterval(() => this.onTick(), 250);
  }
  stop() {
    this.generation++; clearInterval(this.timer); this.feed?.stop(); this.news?.stop(); this.free?.stop(); this.feed = this.news = this.free = this.claude = undefined; this.quotes = {}; this.quoteErrors = {}; this.freeLevels = {}; this.feedState = { s: "idle" };
    if (this.store) { this.saveSessions(); this.store.close(); this.store = undefined; }
  }
  apply(s: AppSettings) { this.stop(); this.settings = s; this.start(); }
  private source(s: Sym, i: SourceInfo) {
    const old = this.engines[s].source; if (old && old.contract !== i.contract) { this.engines[s] = this.newEngine(s); this.store?.log("info", "contract", `${s}: انتقال من ${old.contract} إلى ${i.contract}`); }
    const e = this.engines[s], first = !e.source; e.setSource(i); if (first && i.kind === "live" && this.store) e.sessions.restore(this.store.sessions(i.contract, this.settings.source === "databento" ? nowUs() - Math.trunc(23.5 * 3600) * SEC : nowUs()));
  }
  private receive(s: Sym, events: MarketEvent[]) {
    for (const e of events) {
      // A catch-up replays the whole day, so it starts from an empty engine. Otherwise volume would be counted twice.
      if (e.k === "backfill" && e.on) { const src = this.engines[s].source; this.engines[s] = this.newEngine(s); if (src?.kind === "simulated") this.engines[s].setSource(src); }
      this.engines[s].process(e);
    }
  }
  private alert(a: AlertEvent) { if (!this.gate.allow(a)) return; const x = this.settings.source === "demo" ? { ...a, title: `[محاكاة] ${a.title}` } : a; this.store?.saveAlert(x); this.onNotify?.(x); }
  private saveSessions() { for (const s of SYMBOLS) { const e = this.engines[s]; if (e.source) this.store?.saveSessions([...e.sessions.ranges.values()].flat(), e.source.contract); } }
  private onTick() {
    this.tick++; const n = nowUs(), src = this.settings.source, snaps = {} as Record<Sym, MarketSnapshot>;
    for (const s of SYMBOLS) {
      const e = this.engines[s];
      // Lets candles close and windows roll when the market is quiet but the link is alive.
      if (e.quality(e.now, n).ok) e.process(ev(n + e.clockOffset, 0, { k: "beat" })); if (this.tick % 40 === 0) e.intermarket = this.inter.snapshot(e.b1.closed);
      const x = snaps[s] = e.snapshot(n), ok = x.quality.ok;
      if (this.wasOK[s] && !ok) { this.store?.log("warn", "quality", `${s}: ${x.quality.reasons.join("، ")}`); if (src === "demo" || isTrading(CME.state(n))) this.alert({ kind: "dataLoss", key: `loss-${s}`, title: `${INST[s].nameAr}: توقفت الإشارات`, body: x.quality.reasons[0] ?? "", ts: n, symbol: s }); }
      this.wasOK[s] = ok;
    }
    if (this.tick % 40 === 0) this.upcoming(n);
    // Without a contract feed nothing changes four times a second.
    if ((src !== "free" && src !== "none") || this.tick % 8 === 1) this.onOutput?.({ markets: snaps, feed: this.feedState, news: this.newsItems, newsState: this.newsState, explanations: this.explained, free: this.quotes, freeErrors: this.quoteErrors, freeLevels: this.freeLevels });
    if (this.tick % 4 === 0) this.writeState(snaps, n); if (this.tick % 240 === 0) { for (const s of SYMBOLS) this.store?.saveProvenance(snaps[s].provenance, s, n); this.saveSessions(); }
    void this.explain(snaps, n);
  }
  /** One notice ten minutes before each important release. */
  private upcoming(n: number) {
    if (this.settings.source === "demo") return;
    for (const x of this.newsItems) if (x.isCalendar && x.impact === 1 && x.time > n && x.time - n <= 10 * MIN) this.alert({ kind: "news", key: `soon-${x.id}`, title: `خبر مهم بعد ${Math.floor((x.time - n) / MIN) + 1} دقائق`, body: `${x.title}، الساعة ${Fmt.shortTime(x.time)} بتوقيت دبي`, ts: n });
  }
  private writeState(m: Record<Sym, MarketSnapshot>, n: number) {
    const s = this.settings.source, f: StateFile = { mode: s === "demo" ? "simulated" : s === "none" ? "no_source" : s === "free" ? "free_reference" : "live", feed: feedAr[this.feedState.s], generatedAt: n, markets: SYMBOLS.map(x => m[x]), news: this.newsItems, freeQuotes: s === "free" ? SYMBOLS.flatMap(x => this.quotes[x] ?? []) : undefined };
    try { writeAtomic(AppPaths.state, JSON.stringify(f), 2); } catch { /* the next second writes it again */ }
  }
  /** One call per active scenario, at most one a minute. */
  private async explain(m: Record<Sym, MarketSnapshot>, n: number) {
    const c = this.claude, s = SYMBOLS.map(x => m[x]).find(x => x.scenario?.status === "active" && this.explained[x.scenario.id] === undefined); if (!c || this.claudeBusy || n - this.lastClaude <= MIN || !s) return;
    this.claudeBusy = true; this.lastClaude = n; const gen = this.generation, id = s.scenario!.id; let text = "", err: string | undefined;
    try { text = await c.explain(s); } catch (e) { err = (e as Error).message; } this.claudeBusy = false; if (gen !== this.generation) return; this.explained[id] = text; if (err) this.store?.log("warn", "claude", err);
  }
}
