import Anthropic from "@anthropic-ai/sdk";
import { rnd } from "../core/time";
import { MarketSnapshot, buyShare, dirAr, statusAr, strategyAr } from "../core/types";
import { Json, http } from "./http";

/** Only derived values: no ticks, no order book, no trade list. */
export function payload(s: MarketSnapshot): Json {
  const c = s.scenario;
  return { instrument: s.symbol, data_kind: s.source?.kind ?? "none", market_state: s.context.marketState, trend_15m: s.context.trend15, trend_60m: s.context.trend60,
    pressure: s.pressure.flatMap(w => { const b = buyShare(w); return b === undefined ? [] : [{ minutes: w.minutes, buy_pct: rnd(b * 100), sell_pct: 100 - rnd(b * 100) }]; }),
    ...(c ? { scenario: { model: strategyAr[c.strategy], direction: dirAr(c.direction), status: statusAr[c.status], entry: [c.entryLow, c.entryHigh], invalidation: c.invalidation, targets: c.targets.map(t => ({ price: t.price, basis: t.basis })), evidence: c.evidence.map(e => ({ name: e.name, met: e.met })), news: c.newsWarning ?? "none" } } : {}) };
}
const SYSTEM = "You explain a futures market scenario to its reader in Arabic. The JSON holds values that a local engine computed. Write one or two short sentences: what supports the scenario, and what weakens it. Use only facts and numbers in the JSON, write digits as 0-9, and do not add prices, probabilities, success rates or advice to trade. If data_kind is simulated, say it is a simulation.";
export function numbers(s: string): [string, number][] {
  const t = s.replace(/[٠-٩۰-۹]/g, c => String((c.charCodeAt(0) & 0xf) % 10)).replace(/٫/g, ".").replace(/٬/g, ","); return [...t.matchAll(/\d[\d,]*(?:\.\d+)?/g)].map(m => [m[0], Number(m[0].replaceAll(",", ""))]);
}
/** First number in the text that is not in the data that was sent. */
export function unknownNumber(text: string, p: Json): string | undefined {
  const known = [15, 60, 1], walk = (v: unknown): void => { if (typeof v === "number") known.push(Math.abs(v)); else if (typeof v === "string") for (const n of numbers(v)) known.push(n[1]); else if (v && typeof v === "object") Object.values(v).forEach(walk); };
  walk(p); return numbers(text).find(n => !known.some(k => Math.abs(k - n[1]) < 1e-6))?.[0];
}
export function readAnswer(r: { stop_reason: string | null; content: { type: string; text?: string }[] }, p: Json): string {
  // Anything but a normal end (refusal, schema failure, cut-off) has no usable text.
  if (r.stop_reason !== "end_turn") throw new Error("لم يقدم Claude تفسيراً"); let s: unknown;
  try { s = JSON.parse(r.content.filter(b => b.type === "text").map(b => b.text ?? "").join("")).summary; } catch { /* handled below */ }
  if (typeof s !== "string" || !s || s.length >= 800) throw new Error("رُفض رد Claude: صيغة غير متوقعة");
  const bad = unknownNumber(s, p); if (bad) throw new Error(`رُفض رد Claude: رقم غير موجود في البيانات: ${bad}`); return s;
}
/** Optional qualitative reading of a scenario. Claude receives derived values as JSON and may only explain them.
 *  The numbers on screen never come from here, and the app works the same without it. */
export class ClaudeClient {
  static readonly model = "claude-opus-5-6"; private api: Anthropic;
  constructor(apiKey: string, baseURL?: string) { this.api = new Anthropic({ apiKey, authToken: null, baseURL: baseURL ?? "https://api.anthropic.com", timeout: 60_000, maxRetries: 1, fetch: (u, i) => http(String(u), i as RequestInit) }); }
  async explain(s: MarketSnapshot): Promise<string> {
    const p = payload(s);
    try {
      const r = await this.api.beta.messages.create({
        model: ClaudeClient.model, max_tokens: 4000, system: SYSTEM, betas: ["server-side-fallback-2026-07-01"], fallbacks: "default", messages: [{ role: "user", content: JSON.stringify(p) }],
        output_config: { effort: "low", format: { type: "json_schema", schema: { type: "object", properties: { summary: { type: "string" } }, required: ["summary"], additionalProperties: false } } },
      });
      return readAnswer(r, p);
    } catch (e) { if (e instanceof Anthropic.APIConnectionError) throw new Error("تعذر الوصول إلى Claude API"); if (e instanceof Anthropic.APIError) throw new Error(`Claude API أعاد الرمز ${e.status}`); throw e; }
  }
}
