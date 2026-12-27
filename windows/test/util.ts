import { SEC, parseIso } from "../src/core/time";
import { Aggressor, FeedSink, MarketEvent, ev } from "../src/core/types";
export const t = (iso: string) => parseIso(iso)!;
export const T0 = t("2026-12-16T15:00:00Z");
export const trade = (ts: number, price: number, size: number, agg: Aggressor): MarketEvent => ev(ts, ts, { k: "trade", price, size, agg });
export const sink = (p: Partial<FeedSink>): FeedSink => ({ events() {}, state() {}, source() {}, related() {}, ...p });
export const wait = (s: number) => new Promise(r => setTimeout(r, s * 1000));
export async function until(ok: () => boolean, s = 10) { for (let i = 0; i < s * 50; i++) { try { if (ok()) return; } catch { /* not yet */ } await wait(0.02); } throw new Error("timed out"); }
export { SEC };
