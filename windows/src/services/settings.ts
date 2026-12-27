import { DEFAULT_SESSIONS, SessionDef } from "../core/sessions";
import { validZone } from "../core/time";
import { ALERTS, AlertKind, EngineConfig, ExternalLevel, STRATEGIES, SYMBOLS, Sym, defaultConfig } from "../core/types";
import type { SourceChoice } from "./names";
import { AppPaths, readJson, writeAtomic } from "./paths";

export { sourceAr } from "./names"; export type { SourceChoice } from "./names";
export type NewsSource = "official" | "financialJuice";
export type NewsChannel = "calendar" | "news" | "both";
export const DEFAULT_PORT = 47831;
export interface AppSettings {
  source: SourceChoice; configs: Record<Sym, EngineConfig>; sessions: SessionDef[]; alerts: AlertKind[]; newsSource: NewsSource; newsChannel: NewsChannel;
  /** Off until the user turns it on: it sends derived values to Anthropic. */ claudeEnabled: boolean; bridgePort: number; levels: ExternalLevel[];
  /** The "still running in the tray" notice was shown. */ trayNotice: boolean;
}
export const defaultSettings = (): AppSettings => ({
  source: "free", configs: { GC: defaultConfig("GC"), NQ: defaultConfig("NQ") }, sessions: DEFAULT_SESSIONS.map(s => ({ ...s })), alerts: [...ALERTS], newsSource: "official", newsChannel: "calendar", claudeEnabled: false, bridgePort: DEFAULT_PORT, levels: [], trayNotice: false,
});
const oneOf = <T>(v: unknown, all: T[], d: T) => all.includes(v as T) ? v as T : d;
const known = <T>(v: unknown, all: T[], d: T[]) => Array.isArray(v) ? all.filter(x => v.includes(x)) : d;
/** Settings written by another version keep what is valid; everything else gets its default. */
export function parseSettings(o: any): AppSettings {
  const d = defaultSettings(); if (!o || typeof o !== "object") return d;
  for (const s of SYMBOLS) {
    const c: any = d.configs[s], x = o.configs?.[s]; if (!x || typeof x !== "object") continue;
    for (const k of Object.keys(c)) if (typeof x[k] === typeof c[k] && (typeof c[k] !== "number" || Number.isFinite(x[k])) && !Array.isArray(c[k])) c[k] = x[k];
    c.enabled = known(x.enabled, STRATEGIES, c.enabled); if (typeof x.calibratedFrom === "string") c.calibratedFrom = x.calibratedFrom;
  }
  const min = (v: unknown) => Number.isInteger(v) && (v as number) >= 0 && (v as number) < 1440;
  if (Array.isArray(o.sessions) && o.sessions.every((s: any) => s && typeof s.id === "string" && typeof s.nameAr === "string" && typeof s.tz === "string" && validZone(s.tz) && min(s.startMin) && min(s.endMin) && s.startMin !== s.endMin)) d.sessions = o.sessions;
  if (Array.isArray(o.levels)) d.levels = o.levels.filter((l: any) => l && typeof l.instrument === "string" && typeof l.name === "string" && Number.isFinite(l.price)).slice(0, 200);
  return { ...d, source: oneOf(o.source, ["none", "free", "demo", "databento", "bridge"], d.source), alerts: known(o.alerts, ALERTS, d.alerts), newsSource: oneOf(o.newsSource, ["official", "financialJuice"], d.newsSource), newsChannel: oneOf(o.newsChannel, ["calendar", "news", "both"], d.newsChannel),
    claudeEnabled: o.claudeEnabled === true, trayNotice: o.trayNotice === true, bridgePort: Number.isInteger(o.bridgePort) && o.bridgePort >= 1024 && o.bridgePort < 65536 ? o.bridgePort : d.bridgePort };
}
export const loadSettings = () => parseSettings(readJson(AppPaths.settings));
export function saveSettings(s: AppSettings) { AppPaths.ensure(); writeAtomic(AppPaths.settings, JSON.stringify(s, null, 2)); }
