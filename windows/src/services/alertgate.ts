import { SEC } from "../core/time";
import { ALERTS, AlertEvent, AlertKind } from "../core/types";

export const COOLDOWN: Record<AlertKind, number> = { scenarioReady: 60, scenarioChanged: 60, entryZone: 900, news: 3600, pressureShift: 600, liquidityNear: 1800, sessionBreak: 1800, dataLoss: 300 };
/** Decides which alerts reach the user: same key once per cooldown, and a cap over all alerts. */
export class AlertGate {
  private last = new Map<string, number>(); private recent: number[] = []; private enabled: Set<AlertKind>;
  constructor(enabled: AlertKind[] = ALERTS) { this.enabled = new Set(enabled); }
  allow(a: AlertEvent): boolean {
    if (!this.enabled.has(a.kind)) return false;
    const t = this.last.get(a.key); if (t !== undefined && a.ts - t < COOLDOWN[a.kind] * SEC) return false;
    this.recent = this.recent.filter(x => a.ts - x <= 300 * SEC); const vital = a.kind === "scenarioReady" || a.kind === "scenarioChanged" || a.kind === "dataLoss";
    if (!vital && this.recent.length >= 4) return false;
    this.last.set(a.key, a.ts); if (!vital) this.recent.push(a.ts);
    if (this.last.size > 1000) for (const [k, v] of this.last) if (a.ts - v >= 7200 * SEC) this.last.delete(k);
    return true;
  }
}
