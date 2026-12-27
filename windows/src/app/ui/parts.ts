import { CME, MarketState, isTrading } from "../../core/sessions";
import { Fmt, SEC, nowUs, pad } from "../../core/time";
import { FeedState, INST, MarketSnapshot, NewsItem, SYMBOLS, Sym, feedAr } from "../../core/types";
import type { Output } from "../../services/hub";
import type { AppState, Bridge } from "../ipc";
import { Piece, Safe, h } from "./dom";

declare global { interface Window { app: Bridge } }
export const bridge = window.app;

/** The latest state from the main process, with the questions every screen asks about it. */
export const M = {
  state: undefined as unknown as AppState, out: undefined as Output | undefined,
  get sym(): Sym { return M.state.symbol; }, get market(): MarketSnapshot | undefined { return M.out?.markets[M.state.symbol]; }, get demo() { return M.state.simulating; },
  get noSource() { return !M.demo && M.state.settings.source === "none"; }, get free() { return !M.demo && M.state.settings.source === "free"; },
  get upcoming(): NewsItem[] { const n = nowUs(); return (M.out?.news ?? []).filter(x => x.isCalendar && x.time > n); },
  get headlines(): NewsItem[] { return (M.out?.news ?? []).filter(x => !x.isCalendar).sort((a, b) => b.time - a.time).slice(0, 8); },
  /** Real mode while the exchange is closed: nothing counts down and old prices are marked as old. */
  get closed(): MarketState | undefined { const c = CME.state(nowUs()); return M.demo || isTrading(c) ? undefined : c; },
  get feed(): FeedState { return M.out?.feed ?? { s: "connecting" }; },
  source(id: string): string { const p = M.market?.provenance.find(x => x.id === id); return p ? `${p.source}\n${p.method}\n${Fmt.dateTime(p.eventTime)} دبي` : ""; },
};
export const feedText = (f: FeedState) => feedAr[f.s];
/** Isolates a value from the text around it: numbers and Latin read left to right, anything with Arabic reads right to left. */
export const iso = (s: string | number) => `${/[\u0600-\u06FF]/.test(String(s)) ? "\u2067" : "\u2066"}${s}\u2069`;
export const signed = (v: number, d: number) => iso((v > 0 ? "+" : v < 0 ? "-" : "") + Fmt.number(Math.abs(v), d));
export const pct = (v: number) => Math.round(v * 100);
export const change = (c: number) => (c > 0 ? "+" : c < 0 ? "-" : "") + Fmt.number(Math.abs(c), 2) + "%";
export const num = (s: string | number, cls = "", tip = "") => h`<span class="n ${cls}" title="${tip}">${iso(s)}</span>`;
export const title = (t: string, note?: string) => h`<div class="title"><h2>${t}</h2>${note && h`<span class="s11">${note}</span>`}</div>`;
/** Quiet segmented choice. `act` names the action, `v` the value it gets. */
export const choice = <T extends string | number>(act: string, items: [T, string][], sel: T, cls = "") => h`<div class="choice ${cls}" role="group">${items.map(([v, l]) => h`<button data-act="${act}" data-v="${v}" aria-pressed="${sel === v ? "true" : "false"}">${iso(l)}</button>`)}</div>`;
export const symbols = (cls = "") => choice("symbol", SYMBOLS.map((s): [Sym, string] => [s, s]), M.sym, cls);
export const button = (act: string, label: string, cls = "", off = false, v = "") => h`<button class="${cls}" data-act="${act}" data-v="${v}" ${off && h`disabled`}>${label}</button>`;
export const card = (body: Piece, cls = "", tip = "") => h`<section class="card ${cls}" title="${tip}">${body}</section>`;
export const demoStrip = () => h`<div class="demo"><b>محاكاة</b><span>أسعار وهمية لتجربة التطبيق. ليست أسعار السوق ولا تصلح للتداول.</span><i class="gap"></i>${button("simulate", "إيقاف المحاكاة", "white", false, "off")}</div>`;
export const nameAr = (s: Sym) => INST[s].nameAr;
/** When the exchange opens next, in Dubai time, with a countdown. */
export function opensAt(): Safe { const n = nowUs(), o = CME.nextOpen(n), s = Math.max(0, Math.floor((o - n) / SEC)); return h`<span class="tab">يفتح ${iso(Fmt.arabicDay(o))} الساعة ${iso(Fmt.shortTime(o))} بتوقيت دبي، بعد ${iso(`${Math.floor(s / 3600)}:${pad(Math.floor(s / 60) % 60)}:${pad(s % 60)}`)}</span>`; }
/** "بعد 3 أيام", then hours and minutes, then a countdown in the last hour. */
export function until(t: number): string {
  const s = Math.max(0, Math.floor((t - nowUs()) / SEC)), d = Math.floor(s / 86400);
  if (d >= 2) return d === 2 ? "بعد يومين" : `بعد ${iso(d)} ${d <= 10 ? "أيام" : "يوماً"}`;
  return s >= 3600 ? `بعد ${iso(`${Math.floor(s / 3600)}:${pad(Math.floor(s / 60) % 60)}`)} ساعة` : `بعد ${iso(`${pad(Math.floor(s / 60))}:${pad(s % 60)}`)} دقيقة`;
}
export const when = (t: number) => nowUs() - t < 20 * 3600 * SEC ? Fmt.shortTime(t) : Fmt.arabicDay(t);
