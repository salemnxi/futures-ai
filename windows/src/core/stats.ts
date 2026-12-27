import { MIN } from "./time";
import { DataKind, Direction, EngineConfig, StrategyID, Sym } from "./types";

/** r: net result in multiples of the initial risk, after commission and slippage. */
export interface SimTrade { strategy: StrategyID; direction: Direction; date: string; session: string; trending: boolean; nearNews: boolean; entryTs: number; exitTs: number; entry: number; exit: number; outcome: "target" | "stop" | "time"; r: number; netUSD: number }
const minutes = (t: SimTrade) => (t.exitTs - t.entryTs) / MIN;
export interface Stats { id: string; n: number; targetFirst: number; hitRate?: number; hitLow?: number; hitHigh?: number; meanR?: number; meanUSD?: number; medianMinutes?: number; maxDrawdownR?: number; sufficient: boolean }
export interface BacktestReport {
  id: string; symbol: Sym; dataset: string; kind: DataKind; createdAt: number; firstDate: string; lastDate: string; calibrationDays: number; embargoDays: number; testDays: number; config: EngineConfig; calibrated: boolean; hadBook: boolean;
  trades: number; missedEntries: number; rejectedPrices: number; overall: Stats; byStrategy: Stats[]; bySession: Stats[]; byRegime: Stats[]; byNews: Stats[]; notes: string[];
}
/** Performance numbers may be shown only for historical exchange data with a large enough unseen sample. */
export const displayable = (r: BacktestReport) => r.kind === "historical" && r.overall.sufficient;
export const MIN_SAMPLE = 100;
export function wilson(k: number, n: number, z = 1.96): [number, number] | undefined {
  if (n <= 0) return undefined; const p = k / n, d = 1 + z * z / n, c = (p + z * z / (2 * n)) / d, h = z / d * Math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)); return [Math.max(0, c - h), Math.min(1, c + h)];
}
export function stats(id: string, t: SimTrade[]): Stats {
  const n = t.length, k = t.filter(x => x.outcome === "target").length, w = wilson(k, n); let eq = 0, peak = 0, dd = 0;
  for (const x of [...t].sort((a, b) => a.exitTs - b.exitTs)) { eq += x.r; peak = Math.max(peak, eq); dd = Math.max(dd, peak - eq); }
  if (!n) return { id, n, targetFirst: 0, sufficient: false };
  return { id, n, targetFirst: k, hitRate: k / n, hitLow: w![0], hitHigh: w![1], meanR: t.reduce((a, x) => a + x.r, 0) / n, meanUSD: t.reduce((a, x) => a + x.netUSD, 0) / n, medianMinutes: t.map(minutes).sort((a, b) => a - b)[n >> 1], maxDrawdownR: dd, sufficient: n >= MIN_SAMPLE };
}
