import { readFileSync } from "node:fs";
import { gunzipSync } from "node:zlib";

/** Output of the Mac app's own Swift engine for the same synthetic market. See docs/WINDOWS.md for how it was made. */
export const golden = (name: string) => JSON.parse(gunzipSync(readFileSync(`test/golden/${name}.json.gz`)).toString());

const TIMES = new Set(["ts", "start", "end", "generatedAt", "eventTime", "lastEvent", "lastRecv", "createdAt", "updatedAt", "activatedAt", "touchedAt", "clockOffset", "entryTs", "exitTs"]);
/** Every difference between ours and theirs. Swift times are nanoseconds, ours microseconds. Text and integers must be identical; fractions may differ in the last bits. */
export function diff(ours: any, theirs: any, path = "", out: string[] = [], key = ""): string[] {
  if (out.length >= 20) return out;
  if (typeof theirs === "number" && typeof ours === "number") {
    const t = TIMES.has(key) ? Math.round(theirs / 1000) : theirs;
    if (Math.abs(ours - t) > 1e-9 * Math.max(1, Math.abs(t))) out.push(`${path}: ${ours} != ${t}`);
  } else if (Array.isArray(theirs) && Array.isArray(ours)) {
    if (ours.length !== theirs.length) out.push(`${path}.length: ${ours.length} != ${theirs.length}`);
    for (let i = 0; i < Math.min(ours.length, theirs.length); i++) diff(ours[i], theirs[i], `${path}[${i}]`, out, key);
  } else if (theirs && ours && typeof theirs === "object" && typeof ours === "object") {
    for (const k of new Set([...Object.keys(theirs), ...Object.keys(ours)])) diff(ours[k], theirs[k], `${path}.${k}`, out, k);
  } else if (ours !== theirs) out.push(`${path}: ${JSON.stringify(ours)} != ${JSON.stringify(theirs)}`);
  return out;
}
