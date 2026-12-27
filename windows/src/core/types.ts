import { Fmt, rnd } from "./time";

/** The two products this app covers. Engines keep prices as integer ticks, so GC (0.10) and NQ (0.25) never mix through rounding. */
export type Sym = "GC" | "NQ";
export const SYMBOLS: Sym[] = ["GC", "NQ"];
export interface Instrument {
  id: Sym; tickSize: number; /** USD per 1.00 of price, one contract. */ pointValue: number; tickValue: number; decimals: number; exchange: string; nameAr: string;
  /** Start of the opening range, minutes after midnight New York (08:20 COMEX pit open, 09:30 cash open). */ openingRangeStartNY: number;
}
export const INST: Record<Sym, Instrument> = {
  GC: { id: "GC", tickSize: 0.1, pointValue: 100, tickValue: 10, decimals: 1, exchange: "COMEX", nameAr: "الذهب", openingRangeStartNY: 500 },
  NQ: { id: "NQ", tickSize: 0.25, pointValue: 20, tickValue: 5, decimals: 2, exchange: "CME", nameAr: "ناسداك", openingRangeStartNY: 570 },
};
export const toTicks = (s: Sym, price: number) => rnd(price / INST[s].tickSize);
export const toPrice = (s: Sym, ticks: number) => ticks / (s === "GC" ? 10 : 4);
/** undefined when the price is not a multiple of the tick: the caller must reject it, not round it. */
export function exactTicks(s: Sym, price: number): number | undefined {
  if (!Number.isFinite(price) || Math.abs(price) >= 1e9) return undefined;
  const k = INST[s].tickSize, t = rnd(price / k); return Math.abs(t * k - price) < k * 1e-3 ? t : undefined;
}
export const text = (s: Sym, price: number) => Fmt.number(price, INST[s].decimals);

export type Side = "B" | "A";
export type Aggressor = "buy" | "sell" | "unknown";
export type Direction = "long" | "short";
export const sign = (d: Direction) => d === "long" ? 1 : -1;
export const opposite = (d: Direction): Direction => d === "long" ? "short" : "long";
export const dirAr = (d: Direction) => d === "long" ? "صعودي" : "هبوطي";
/** Exchange order ids beyond 2^53 are kept as text, so two ids never become one. */
export type OrderID = number | string;

/** trade: executed, `agg` as reported, never guessed. order: one resting order (MBO). fill: execution of a known order, does not change the book.
 *  level: absolute size at a price (MBP). gap: the source lost messages. backfill: start or end of a catch-up; no signals while it runs. */
export type Kind =
  | { k: "trade"; price: number; size: number; agg: Aggressor }
  | { k: "order"; act: "A" | "M" | "C"; id: OrderID; side: Side; price: number; size: number }
  | { k: "fill"; id: OrderID; price: number; size: number }
  | { k: "level"; side: Side; price: number; size: number }
  | { k: "clear" } | { k: "settlement"; price: number } | { k: "gap"; why: string } | { k: "backfill"; on: boolean } | { k: "beat" };
/** ts: exchange time where the source gives one. recv: when this computer received it. last: the book is consistent only after it. snap: snapshot, not a live change. */
export type MarketEvent = Kind & { ts: number; recv: number; last: boolean; snap: boolean };
export const ev = (ts: number, recv: number, kind: Kind, last = true, snap = false): MarketEvent => ({ ...kind, ts, recv, last, snap });

export type DataKind = "live" | "delayed" | "historical" | "simulated";
export const kindAr: Record<DataKind, string> = { live: "مباشرة", delayed: "متأخرة", historical: "تاريخية", simulated: "محاكاة" };
export interface SourceInfo { provider: string; contract: string; kind: DataKind; hasMBO: boolean }
export interface FeedState { s: "idle" | "connecting" | "connected" | "reconnecting" | "failed"; detail?: string }
export const feedAr: Record<FeedState["s"], string> = { idle: "غير متصل", connecting: "جارٍ الاتصال", connected: "متصل", reconnecting: "إعادة اتصال", failed: "تعذر الاتصال" };
export interface FeedSink {
  events(s: Sym, e: MarketEvent[]): void; state(s: FeedState): void; source(s: Sym, i: SourceInfo): void;
  /** Background price of a related market (name, close, event time). */ related(name: string, close: number, ts: number): void;
}
export interface MarketFeed { start(sink: FeedSink): void; stop(): void }

export type LiquidityState = "new" | "stable" | "growing" | "pulling" | "filling";
export const liqAr: Record<LiquidityState, string> = { new: "جديدة", stable: "مستقرة", growing: "متزايدة", pulling: "تُسحب", filling: "تُنفّذ" };
export interface LiquidityLevel { side: Side; price: number; size: number; orders: number; distance: number; state: LiquidityState }
/** unknown: volume whose aggressor the source did not report. Counted, never assigned. */
export interface PressureWindow { minutes: number; buy: number; sell: number; unknown: number; coveredSec: number; prevBuyShare?: number }
export const buyShare = (w: PressureWindow) => w.buy + w.sell > 0 ? w.buy / (w.buy + w.sell) : undefined;
export const windowComplete = (w: PressureWindow) => w.coveredSec >= w.minutes * 60 - 2;
export type BreakState = "none" | "running" | "broken" | "rejected";
export const breakAr: Record<BreakState, string> = { none: "لم يُخترق", running: "قيد التشكل", broken: "مخترق", rejected: "اختراق ثم رفض" };
/** complete is false when the data does not cover the session from its start. */
export interface SessionRange { id: string; nameAr: string; start: number; end: number; high: number; low: number; highState: BreakState; lowState: BreakState; complete: boolean; active: boolean }
export type ScenarioStatus = "waiting" | "incomplete" | "active" | "cancelled" | "completed";
export const statusAr: Record<ScenarioStatus, string> = { waiting: "انتظار", incomplete: "تأكيد غير مكتمل", active: "سيناريو نشط", cancelled: "ملغى", completed: "بلغ الهدف" };
export type EvidenceGroup = "location" | "structure" | "flow" | "liquidity" | "context";
export interface Evidence { name: string; group: EvidenceGroup; met: boolean; required: boolean }
/** basis: which computed level this is. A target always has one. */
export interface PriceTarget { price: number; basis: string }
export type StrategyID = "absorptionReversal" | "failedBreakout" | "vwapReclaim" | "trendPullback" | "sweepReversal" | "openingRangeBreakout" | "sessionRejection";
export const STRATEGIES: StrategyID[] = ["absorptionReversal", "failedBreakout", "vwapReclaim", "trendPullback", "sweepReversal", "openingRangeBreakout", "sessionRejection"];
export const strategyAr: Record<StrategyID, string> = {
  absorptionReversal: "انعكاس الامتصاص", failedBreakout: "اختراق فاشل", vwapReclaim: "استعادة VWAP", trendPullback: "ارتداد مع الاتجاه",
  sweepReversal: "انعكاس سحب السيولة", openingRangeBreakout: "اختراق نطاق الافتتاح", sessionRejection: "رفض قمة أو قاع جلسة",
};
export interface Scenario {
  id: string; symbol: Sym; strategy: StrategyID; direction: Direction; status: ScenarioStatus; entryLow: number; entryHigh: number; invalidation: number; targets: PriceTarget[];
  reason: string; statusNote?: string; evidence: Evidence[]; newsWarning?: string; createdAt: number; updatedAt: number; activatedAt?: number; sessionID?: string; trending: boolean;
}
export type ZoneState = "waiting" | "inside" | "left" | "confirmed";
export const zoneAr: Record<ZoneState, string> = { waiting: "انتظار وصول السعر", inside: "السعر داخل المنطقة، دون تأكيد", left: "لُمست وخرج السعر منها", confirmed: "تأكدت بسيناريو نشط" };
/** A price area where independent computed levels meet. It is a place to watch: only an active scenario confirms it. */
export interface EntryZone {
  id: string; direction: Direction; low: number; high: number; invalidation: number; targets: PriceTarget[]; basis: string[]; state: ZoneState;
  /** Signed distance from the price to the nearest edge; 0 inside. */ distance: number; againstTrend: boolean; createdAt: number; touchedAt?: number;
}
export const zoneReason = (z: EntryZone) => "التقاء " + z.basis.join(" مع ") + ".";
/** blocked: why nothing is shown at all. */
export interface EntryZones { buy?: EntryZone; sell?: EntryZone; blocked?: string }
export interface ProvenanceItem { id: string; value: string; source: string; method: string; eventTime: number }
export interface DataQuality { ok: boolean; reasons: string[]; latencyMs?: number; lastEvent: number; lastRecv: number }
export interface ProfileSnapshot { poc: number; vah: number; val: number; vwap: number; volume: number }
/** estimated: inferred by an algorithm, not reported by the exchange. */
export interface FlowMark { price: number; size: number; direction: Direction; ts: number; estimated: boolean; note: string }
export interface FlowSnapshot {
  delta1m: number; cvd: number; stackedBuy: number[]; stackedSell: number[]; absorptions: FlowMark[]; icebergs: FlowMark[]; sweeps: FlowMark[]; divergences: FlowMark[]; topExecuted: FlowMark[];
}
export interface RelatedMarket { id: string; changePct: number; correlation?: number; samples: number }
export interface ContextSnapshot {
  trend5: number; trend15: number; trend60: number; atr1?: number; atr5?: number; atr15?: number; efficiency?: number; momentum?: number; marketState: string; intermarket: RelatedMarket[]; riskNotes: string[];
}
export interface NewsItem {
  id: string; title: string; country: string; time: number; impact: number; actual?: string; forecast?: string; previous?: string; source: string; isCalendar: boolean; url?: string;
}
export interface ExternalLevel { instrument: string; name: string; price: number }
/** Visible resting orders near the price. Not executed volume. range: distance counted on each side. buyShare: average of the last ten seconds; before: ten seconds, a minute earlier. */
export interface BookPressure { bid: number; ask: number; range: number; buyShare: number; before?: number }
export interface MarketSnapshot {
  symbol: Sym; source?: SourceInfo; quality: DataQuality; price?: number; bid?: number; ask?: number; changePct?: number; changeBasis?: string;
  sellLiquidity: LiquidityLevel[]; buyLiquidity: LiquidityLevel[]; bookCoverage?: string; bookPressure?: BookPressure; pressure: PressureWindow[];
  sessions: SessionRange[]; extendedSessions: SessionRange[]; profile?: ProfileSnapshot; flow: FlowSnapshot; context: ContextSnapshot; scenario?: Scenario; zones: EntryZones; provenance: ProvenanceItem[];
  /** Estimated exchange clock minus local clock. Countdown timers use it. */ clockOffset: number; generatedAt: number;
}

export type AlertKind = "scenarioReady" | "scenarioChanged" | "entryZone" | "pressureShift" | "liquidityNear" | "sessionBreak" | "news" | "dataLoss";
export const ALERTS: AlertKind[] = ["scenarioReady", "scenarioChanged", "entryZone", "pressureShift", "liquidityNear", "sessionBreak", "news", "dataLoss"];
export const alertAr: Record<AlertKind, string> = {
  scenarioReady: "اكتمال شروط سيناريو", scenarioChanged: "تغير حالة السيناريو", entryZone: "وصول السعر إلى منطقة محتملة", pressureShift: "تغير ملحوظ في الضغط",
  liquidityNear: "اقتراب من سيولة مهمة", sessionBreak: "قمة أو قاع جلسة", news: "خبر اقتصادي مهم", dataLoss: "انقطاع البيانات",
};
export interface AlertEvent { kind: AlertKind; key: string; title: string; body: string; ts: number; symbol?: Sym }

/** Every threshold the engines use, per instrument. Defaults are starting points, not calibrated values. */
export interface EngineConfig {
  enabled: StrategyID[]; staleAfterSec: number; maxLatencySec: number; minHistoryMinutes: number; /** Off only for back tests on trade-only files. */ requireBook: boolean;
  absorptionWindowSec: number; absorptionVolumeMultiple: number; stackedImbalanceRatio: number; stackedImbalanceCount: number; sweepReturnSec: number; failedBreakoutMinutes: number; openingRangeMinutes: number;
  /** Share of aggressive volume in the scenario direction that counts as confirmation. */ pressureConfirm: number; /** Opposite share that vetoes a scenario. */ pressureVeto: number;
  minEvidenceGroups: number; minRewardRisk: number; stopBufferATR: number; maxStopATR: number; newsBlockBeforeMin: number; newsBlockAfterMin: number; maxScenarioMinutes: number; setupExpiryMinutes: number;
  commissionPerSide: number; slippageTicks: number; calibratedFrom?: string;
}
export function defaultConfig(s: Sym): EngineConfig {
  const c: EngineConfig = {
    enabled: [...STRATEGIES], staleAfterSec: 15, maxLatencySec: 3, minHistoryMinutes: 60, requireBook: true, absorptionWindowSec: 60, absorptionVolumeMultiple: 4, stackedImbalanceRatio: 3, stackedImbalanceCount: 3,
    sweepReturnSec: 180, failedBreakoutMinutes: 15, openingRangeMinutes: 15, pressureConfirm: 0.55, pressureVeto: 0.62, minEvidenceGroups: 3, minRewardRisk: 1, stopBufferATR: 0.25, maxStopATR: 2.5,
    newsBlockBeforeMin: 10, newsBlockAfterMin: 5, maxScenarioMinutes: 60, setupExpiryMinutes: 10, commissionPerSide: 2.5, slippageTicks: 1,
  };
  if (s === "NQ") { c.absorptionVolumeMultiple = 5; c.stopBufferATR = 0.3; c.slippageTicks = 2; }
  return c;
}
