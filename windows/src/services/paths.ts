import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

/** Roaming app data is readable only by this Windows user. FUTURES_HOME overrides it, so tests never touch the user's data. */
const root = () => process.env.FUTURES_HOME ?? join(process.env.APPDATA ?? join(homedir(), ".config"), "FuturesAI");
export const AppPaths = {
  get root() { return root(); }, get state() { return join(root(), "state.json"); }, get backtests() { return join(root(), "backtests"); },
  get bridgeToken() { return join(root(), "bridge-token"); }, get settings() { return join(root(), "settings.json"); },
  ensure() { mkdirSync(root(), { recursive: true, mode: 0o700 }); },
};
/** Readers see the old file or the new one, never half of it. Windows refuses the swap while another program has the file open, so it is tried again. */
export function writeAtomic(path: string, text: string, tries = 5) {
  const tmp = `${path}.${process.pid}.tmp`; writeFileSync(tmp, text, { mode: 0o600 });
  for (let i = 1; ; i++) try { return renameSync(tmp, path); } catch (e) { if (i >= tries) { rmSync(tmp, { force: true }); throw e; } Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5 * i); }
}
export const readJson = (path: string): any => { try { return JSON.parse(readFileSync(path, "utf8")); } catch { return undefined; } };
