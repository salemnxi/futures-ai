import { mkdirSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { BacktestReport } from "../core/stats";
import { AppPaths, readJson, writeAtomic } from "./paths";

export function saveReport(r: BacktestReport): string { mkdirSync(AppPaths.backtests, { recursive: true }); const p = join(AppPaths.backtests, `${r.id}.json`); writeAtomic(p, JSON.stringify(r, null, 2)); return p; }
export function loadReports(): BacktestReport[] {
  let f: string[] = []; try { f = readdirSync(AppPaths.backtests).filter(x => x.endsWith(".json")); } catch { /* none yet */ }
  return f.map(x => readJson(join(AppPaths.backtests, x)) as BacktestReport).filter(r => r?.overall && r.config && Array.isArray(r.notes)).sort((a, b) => b.createdAt - a.createdAt);
}
