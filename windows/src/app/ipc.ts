import type { AlertEvent, Scenario, Sym } from "../core/types";
import type { BacktestReport } from "../core/stats";
import type { Output } from "../services/hub";
import type { SecretID } from "../services/secrets";
import type { AppSettings } from "../services/settings";
import type { LogRow } from "../services/store";

/** What every window shows. The main process owns it, so all windows agree. */
export interface AppState { symbol: Sym; pressureWindow: number; settings: AppSettings; simulating: boolean; keys: Partial<Record<SecretID, boolean>> }
export type WindowName = "main" | "details" | "settings";
export interface LogPage { rows: LogRow[]; scenarios: Scenario[] }
/** Window to main process, without an answer. */
export interface Commands { symbol: Sym; pressureWindow: number; simulate: boolean; open: WindowName; link: string; apply: AppSettings; dataFolder: null; ready: null }
/** Window to main process, with an answer. */
export interface Requests {
  setKey: [{ id: SecretID; value: string }, boolean]; removeKey: [SecretID, boolean]; log: [null, LogPage]; reports: [null, BacktestReport[]];
  levels: [null, { levels?: AppSettings["levels"]; error?: string } | undefined];
}
export interface Bridge {
  send<K extends keyof Commands>(k: K, v: Commands[K]): void;
  ask<K extends keyof Requests>(k: K, v: Requests[K][0]): Promise<Requests[K][1]>;
  onState(f: (s: AppState) => void): void; onOutput(f: (o: Output | undefined) => void): void;
}
/** Main process to the engine process and back. `gen` counts restarts, so numbers from before a source change are dropped. */
export type ToEngine = { t: "apply"; settings: AppSettings; gen: number } | { t: "stop" } | { t: "setKey"; n: number; id: SecretID; value: string } | { t: "removeKey"; n: number; id: SecretID } | { t: "log"; n: number };
export type FromEngine = { t: "out"; o: Output; gen: number } | { t: "alert"; a: AlertEvent } | { t: "keys"; keys: AppState["keys"] } | { t: "answer"; n: number; v: unknown } | { t: "stopped" };
