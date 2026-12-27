import { MIN, SEC, rnd } from "./time";
import { Bar, volume } from "./bars";
import { Area } from "./flow";
import { Hit, RefLevel } from "./levels";
import { Direction, EngineConfig, EntryZone, Evidence, EvidenceGroup, FlowMark, INST, LiquidityLevel, PressureWindow, PriceTarget, Scenario, StrategyID, Sym, buyShare, opposite, sign, text, toPrice, toTicks } from "./types";

/** Everything a strategy may look at. All of it is known at `now`; nothing from later bars. */
export interface StrategyContext {
  symbol: Sym; cfg: EngineConfig; now: number; price: number; bars1: Bar[]; bars5: Bar[]; atr1: number; atr5: number; trend15: number; trend60: number; efficiency?: number; vwap?: number; profile?: Area;
  levels: RefLevel[]; p1: PressureWindow; p5: PressureWindow; sellLiq: LiquidityLevel[]; buyLiq: LiquidityLevel[]; absorptions: FlowMark[]; icebergs: FlowMark[]; divergences: FlowMark[];
  sweeps: Hit[]; failed: Hit[]; opening?: { high: number; low: number; end: number };
}
export interface Candidate { strategy: StrategyID; dir: Direction; evidence: Evidence[]; /** Structural price that proves the idea wrong, before the volatility buffer. */ stop: number; reason: string }
const required = (c: Candidate) => c.evidence.filter(e => e.required);
export const requiredMet = (c: Candidate) => required(c).every(e => e.met);
export const groupsMet = (c: { evidence: Evidence[] }) => new Set(c.evidence.filter(e => e.met).map(e => e.group)).size;

const age = (c: StrategyContext, ts: number) => (c.now - ts) / MIN;
/** Share of aggressive volume on the side of `d`. */
const share = (w: PressureWindow, d: Direction) => { const b = buyShare(w); return b === undefined ? undefined : d === "long" ? b : 1 - b; };
const E = (name: string, group: EvidenceGroup, met: boolean, required = false): Evidence => ({ name, group, met, required });
const tick = (c: StrategyContext) => INST[c.symbol].tickSize;
const px = (c: StrategyContext, t: number) => text(c.symbol, toPrice(c.symbol, t));

function common(c: StrategyContext, d: Direction): Evidence[] {
  const near = (d === "long" ? c.buyLiq : c.sellLiq).some(l => Math.abs(l.distance) <= 1.5 * c.atr5 * tick(c) && l.state !== "pulling");
  const ice = c.icebergs.some(x => x.direction === d && age(c, x.ts) <= 10);
  return [E("سيولة معلقة قريبة داعمة", "liquidity", near || ice), E("سياق الساعة أو 15 دقيقة موافق", "context", d === "long" ? c.trend15 > 0 || c.trend60 > 0 : c.trend15 < 0 || c.trend60 < 0)];
}
const flow = (c: StrategyContext, d: Direction) => E("ضغط آخر دقيقة موافق", "flow", (share(c.p1, d) ?? 0) >= c.cfg.pressureConfirm, true);
/** The last closed 1 minute bar closed in direction d and beyond the previous bar's extreme. */
function trigger1m(c: StrategyContext, d: Direction): boolean {
  const b = c.bars1.at(-1), a = c.bars1.at(-2); if (!a || !b) return false;
  return d === "long" ? b.close > a.high && b.close > b.open : b.close < a.low && b.close < b.open;
}
const extreme = (bars: Bar[], d: Direction) => d === "long" ? Math.min(...bars.map(b => b.low)) : Math.max(...bars.map(b => b.high));
const mean = (v: number[]) => v.reduce((a, b) => a + b, 0) / Math.max(1, v.length);
const inside = (c: StrategyContext, h: Hit) => (h.level.price - c.price) * h.level.kind > 0;

/** The seven monitored models. Each returns nothing unless price is at a location that model cares about. */
export const MODELS: Record<StrategyID, (c: StrategyContext) => Candidate | undefined> = {
  absorptionReversal(c) {
    const m = c.absorptions.findLast(x => age(c, x.ts) <= 4); if (!m) return;
    const d = m.direction, p = toTicks(c.symbol, m.price), loc = c.levels.find(l => Math.abs(l.price - p) <= 0.5 * c.atr5);
    const liqNear = [...c.sellLiq, ...c.buyLiq].some(l => Math.abs(l.price - m.price) <= 0.3 * c.atr5 * tick(c)), moved = (c.price - p) * sign(d) >= 0.25 * c.atr1;
    return { strategy: "absorptionReversal", dir: d, evidence: [
      E(`امتصاص ${m.size} عقد عند ${text(c.symbol, m.price)}`, "flow", true, true), E("الموقع عند مستوى مرجعي أو سيولة", "location", !!loc || liqNear, true),
      E("ابتعاد السعر عن منطقة الامتصاص", "structure", moved && trigger1m(c, d), true), E("تباعد الدلتا", "flow", c.divergences.some(x => x.direction === d && age(c, x.ts) <= 20)), ...common(c, d)],
      stop: p, reason: `امتصاص ${d === "long" ? "بيع" : "شراء"} عدواني عند ${text(c.symbol, m.price)}${loc ? ` قرب ${loc.name}` : ""} مع ارتداد السعر.` };
  },
  failedBreakout(c) {
    const h = c.failed.findLast(x => age(c, x.ts) <= 4); if (!h || !inside(c, h)) return;
    return { strategy: "failedBreakout", dir: h.dir, evidence: [E(`إغلاق خارج ${h.level.name} ثم عودة`, "location", true, true), E("إغلاق دقيقة مؤكد داخل النطاق", "structure", trigger1m(c, h.dir), true), flow(c, h.dir), ...common(c, h.dir)],
      stop: h.extreme, reason: `فشل اختراق ${h.level.name} عند ${px(c, h.level.price)} وعاد السعر إلى الداخل.` };
  },
  vwapReclaim(c) {
    const v = c.vwap; if (v === undefined || c.bars1.length < 22) return;
    const last = c.bars1.slice(-2), prior = c.bars1.slice(-22, -2);
    for (const d of ["long", "short"] as Direction[]) {
      const on = (b: Bar) => (b.close - v) * sign(d) > 0;
      if (prior.filter(b => (b.close - v) * sign(d) < 0).length < 15 || !on(last[1])) continue;
      return { strategy: "vwapReclaim", dir: d, evidence: [E("عودة السعر عبر VWAP", "location", true, true), E("إغلاقان متتاليان بعد VWAP", "structure", last.every(on), true), flow(c, d), E("ضغط 5 دقائق موافق", "flow", (share(c.p5, d) ?? 0) >= 0.52), ...common(c, d)],
        stop: extreme(c.bars1.slice(-12), d), reason: `استعادة VWAP عند ${text(c.symbol, v * tick(c))} بعد تداول طويل على الجانب الآخر.` };
    }
    return;
  },
  trendPullback(c) {
    if (c.trend60 === 0 || c.trend60 !== c.trend15 || c.bars5.length < 21) return;
    const d: Direction = c.trend60 > 0 ? "long" : "short", k = 2 / 21, b60 = c.bars5.slice(-60), ema = b60.reduce((e, b) => e + k * (b.close - e), b60[0].close), ext = extreme(c.bars1.slice(-5), d);
    const ref: [string, number][] = [["متوسط 20 على 5 دقائق", ema]]; if (c.vwap !== undefined) ref.push(["VWAP", c.vwap]); if (c.profile) ref.push(["POC", c.profile.poc]);
    const hit = ref.find(r => Math.abs(ext - r[1]) <= 0.3 * c.atr5); if (!hit || (c.price - hit[1]) * sign(d) <= -0.3 * c.atr5) return;
    return { strategy: "trendPullback", dir: d, evidence: [E(`تراجع إلى ${hit[0]}`, "location", true, true), E("اتجاه الساعة و15 دقيقة متوافق", "context", true, true), E("إغلاق دقيقة يستأنف الاتجاه", "structure", trigger1m(c, d), true), flow(c, d), ...common(c, d)],
      stop: ext, reason: `تراجع إلى ${hit[0]} ضمن اتجاه ${d === "long" ? "صاعد" : "هابط"} على الساعة و15 دقيقة.` };
  },
  sweepReversal(c) {
    const h = c.sweeps.findLast(x => age(c, x.ts) <= 4); if (!h || !inside(c, h)) return;
    const vol = c.bars1.slice(-20).map(volume), burst = Math.max(0, ...vol.slice(-3)) >= 1.5 * mean(vol);
    return { strategy: "sweepReversal", dir: h.dir, evidence: [E(`سحب سيولة خلف ${h.level.name}`, "location", true, true), E("اندفاع حجم أثناء السحب", "flow", burst), E("إغلاق دقيقة مؤكد", "structure", trigger1m(c, h.dir), true), flow(c, h.dir), ...common(c, h.dir)],
      stop: h.extreme, reason: `سحب سيولة خلف ${h.level.name} عند ${px(c, h.level.price)} ثم عودة سريعة.` };
  },
  openingRangeBreakout(c) {
    const o = c.opening, b5 = c.bars5.at(-1); if (!o || c.now < o.end || c.now - o.end > 120 * MIN || !b5 || b5.start < o.end) return;
    const d: Direction | undefined = b5.close > o.high ? "long" : b5.close < o.low ? "short" : undefined; if (!d) return;
    const edge = d === "long" ? o.high : o.low; if ((c.price - edge) * sign(d) <= 0) return;
    return { strategy: "openingRangeBreakout", dir: d, evidence: [E("إغلاق 5 دقائق خارج نطاق الافتتاح", "structure", true, true), E("السعر غير ممتد بعيداً عن النطاق", "location", (c.price - edge) * sign(d) <= c.atr5, true), flow(c, d), E("حجم أعلى من المتوسط", "flow", volume(b5) >= 1.2 * mean(c.bars5.slice(-21, -1).map(volume))), ...common(c, d)],
      stop: Math.trunc((o.high + o.low) / 2), reason: `اختراق نطاق الافتتاح عند ${px(c, edge)} بإغلاق 5 دقائق.` };
  },
  sessionRejection(c) {
    const b = c.bars5.at(-1); if (!b || b.high <= b.low) return;
    for (const l of c.levels) {
      if (l.kind === 0 || !l.id.startsWith("s:")) continue;
      const touch = l.kind > 0 ? b.high : b.low; if (Math.abs(touch - l.price) > 0.15 * c.atr5) continue;
      const d: Direction = l.kind > 0 ? "short" : "long", wick = (l.kind > 0 ? b.high - Math.max(b.open, b.close) : Math.min(b.open, b.close) - b.low) / (b.high - b.low);
      return { strategy: "sessionRejection", dir: d, evidence: [E(`ملامسة ${l.name}`, "location", true, true), E("ذيل رفض على شمعة 5 دقائق", "structure", wick >= 0.5, true), E("ابتعاد السعر عن المستوى", "structure", (l.price - c.price) * l.kind > 0.1 * c.atr5, true), flow(c, d), ...common(c, d)],
        stop: touch, reason: `رفض واضح عند ${l.name} ${px(c, l.price)} على شمعة 5 دقائق.` };
    }
    return;
  },
};

/** Targets are existing computed levels only. No level at a sufficient distance means no scenario. */
export function targets(c: StrategyContext, d: Direction, from: number, minDistance: number): PriceTarget[] {
  const pool: [number, string][] = c.levels.map(l => [l.price, l.name]);
  if (c.vwap !== undefined) pool.push([rnd(c.vwap), "VWAP"]);
  if (c.profile) pool.push([c.profile.poc, "POC"], [c.profile.vah, "VAH"], [c.profile.val, "VAL"]);
  for (const l of d === "long" ? c.sellLiq : c.buyLiq) if (l.state !== "pulling") pool.push([toTicks(c.symbol, l.price), `سيولة ${l.size} عقد`]);
  const out: PriceTarget[] = []; let last: number | undefined;
  for (const [p, n] of pool.sort((a, b) => (a[0] - b[0]) * sign(d))) {
    const dist = (p - from) * sign(d); if (dist < minDistance || dist > 6 * c.atr5) continue;
    if (last !== undefined && Math.abs(p - last) < 0.25 * c.atr5) continue;
    out.push({ price: toPrice(c.symbol, p), basis: n }); last = p; if (out.length === 3) break;
  }
  return out;
}
const outward = (x: number, d: Direction) => d === "long" ? Math.floor(x) : Math.ceil(x);

/** Decides whether a candidate may become a scenario. No engine alone can issue one. A string is the reason for a veto, for the log. */
export function supervise(cand: Candidate, c: StrategyContext): Scenario | string {
  const d = cand.dir, g = sign(d), sym = c.symbol, stop = outward(cand.stop - g * Math.max(2, c.cfg.stopBufferATR * c.atr5), d);
  // The entry zone reaches a quarter of a 1 minute ATR around the confirmed price.
  const half = Math.max(1, rnd(0.25 * c.atr1)), lo = c.price - half, hi = c.price + half, worst = d === "long" ? hi : lo, risk = (worst - stop) * g;
  if (risk <= 0 || (d === "long" ? lo - stop : stop - hi) <= 0) return "السعر أصبح عند منطقة الإلغاء";
  if (risk > c.cfg.maxStopATR * c.atr5) return "مسافة الإلغاء أكبر من الحد نسبة إلى التقلب";
  const t = targets(c, d, worst, c.cfg.minRewardRisk * risk);
  if (!t.length) return "لا يوجد مستوى محسوب يصلح هدفاً على مسافة كافية";
  // Material conflicts.
  const opp = share(c.p5, opposite(d)); if (opp !== undefined && opp >= c.cfg.pressureVeto) return "ضغط 5 دقائق معاكس";
  if (c.trend15 === -g && c.trend60 === -g && (c.efficiency ?? 0) >= 0.5) return "اتجاه قوي معاكس على الساعة و15 دقيقة";
  const own = Math.max(1, ...(d === "long" ? c.buyLiq : c.sellLiq).map(l => l.size));
  if ((d === "long" ? c.sellLiq : c.buyLiq).some(l => { const x = (l.price - toPrice(sym, worst)) * g / tick(c); return x > 0 && x < 0.5 * risk && l.size > 2 * own && l.state !== "pulling"; })) return "سيولة معاكسة كبيرة قبل الهدف";
  const status = requiredMet(cand) && groupsMet(cand) >= c.cfg.minEvidenceGroups ? "active" : required(cand).filter(e => e.met).length >= 2 ? "incomplete" : "waiting";
  return { id: `${sym}-${cand.strategy}-${Math.floor(c.now / SEC)}`, symbol: sym, strategy: cand.strategy, direction: d, status, entryLow: toPrice(sym, lo), entryHigh: toPrice(sym, hi), invalidation: toPrice(sym, stop), targets: t,
    reason: cand.reason, evidence: cand.evidence, createdAt: c.now, updatedAt: c.now, activatedAt: status === "active" ? c.now : undefined, trending: (c.efficiency ?? 0) >= 0.35 };
}

// MARK: entry zones
interface Mark { price: number; name: string; group: string; weight: number }
const REACH = 4, SPREAD = 0.4, MIN_WIDTH = 0.3;
function marks(c: StrategyContext, d: Direction): Mark[] {
  const m: Mark[] = c.levels.map(l => ({ price: l.price, name: l.name, group: l.id.startsWith("sw:") ? "swing" : "session", weight: l.id.startsWith("s:day") || l.id.startsWith("s:week") ? 3 : 2 }));
  const add = (price: number, name: string, group: string) => m.push({ price, name, group, weight: 2 });
  if (c.vwap !== undefined) add(rnd(c.vwap), "VWAP", "volume");
  if (c.profile) { add(c.profile.poc, "POC", "volume"); add(c.profile.vah, "VAH", "volume"); add(c.profile.val, "VAL", "volume"); }
  for (const l of d === "long" ? c.buyLiq : c.sellLiq) if (l.state !== "pulling") add(toTicks(c.symbol, l.price), `سيولة ${l.size} عقد`, "book");
  return m;
}
/** Kinds of level inside the zone. Two different kinds are the minimum. */
const groups = (m: Mark[]) => new Set(m.map(x => x.group)).size;
// Names compare by code point, as Swift does for these strings.
const cmp = (a: string, b: string) => a < b ? -1 : a > b ? 1 : 0;

export function buildZone(c: StrategyContext, d: Direction): EntryZone | undefined {
  const a = c.atr5, g = sign(d);
  // Buy zones lie at or below the price, sell zones at or above it.
  const side = marks(c, d).filter(m => { const x = (c.price - m.price) * g; return x >= -0.1 * a && x <= REACH * a; });
  let best: EntryZone | undefined, bestScore = -Infinity;
  for (const s of side) {
    const m = side.filter(x => x.price >= s.price && x.price - s.price <= SPREAD * a); if (groups(m) < 2) continue;
    let lo = Math.min(...m.map(x => x.price)), hi = Math.max(...m.map(x => x.price)); const pad = Math.max(1, Math.ceil((MIN_WIDTH * a - (hi - lo)) / 2)); lo -= pad; hi += pad;
    const z = finish(c, d, lo, hi, m); if (!z) continue;
    const score = groups(m) * 3 + m.reduce((t, x) => t + x.weight, 0) - Math.abs(s.price - c.price) / a * 1.5;
    if (!best || score > bestScore) { best = z; bestScore = score; }
  }
  return best;
}
function finish(c: StrategyContext, d: Direction, lo: number, hi: number, m: Mark[]): EntryZone | undefined {
  const g = sign(d), near = d === "long" ? hi : lo, far = d === "long" ? lo : hi, stop = outward(far - g * Math.max(2, 2 * c.cfg.stopBufferATR * c.atr5), d), risk = (near - stop) * g, p = (t: number) => toPrice(c.symbol, t);
  if (risk > c.cfg.maxStopATR * c.atr5) return undefined;
  const t = targets(c, d, near, c.cfg.minRewardRisk * risk).slice(0, 2); if (!t.length) return undefined;
  const basis: string[] = [], kinds = new Set<string>();
  for (const x of [...m].sort((a, b) => b.weight - a.weight || cmp(a.name, b.name))) if (!kinds.has(x.group)) { kinds.add(x.group); basis.push(x.name); }
  return { id: `${c.symbol}-${d}-${Math.floor(c.now / SEC)}`, direction: d, low: p(lo), high: p(hi), invalidation: p(stop), targets: t, basis, state: "waiting", distance: 0, againstTrend: c.trend15 * g < 0 && c.trend60 * g < 0, createdAt: c.now };
}
/** An issued zone keeps its numbers while two kinds of level still support it. */
export function zoneHolds(z: EntryZone, c: StrategyContext): boolean {
  const e = 0.15 * c.atr5, l = toTicks(c.symbol, z.low), h = toTicks(c.symbol, z.high), g = sign(z.direction), near = z.direction === "long" ? h : l;
  return c.price * g - near * g <= (REACH + 1) * c.atr5 && groups(marks(c, z.direction).filter(m => m.price >= l - e && m.price <= h + e)) >= 2;
}
