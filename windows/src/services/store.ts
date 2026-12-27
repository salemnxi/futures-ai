import { DatabaseSync, SQLInputValue } from "node:sqlite";
import { Range } from "../core/sessions";
import { DAY, SEC, nowUs } from "../core/time";
import { AlertEvent, ProvenanceItem, Scenario, Sym } from "../core/types";
import { redact } from "./redact";

export interface LogRow { ts: number; level: string; area: string; message: string }
const tryJson = (s: string) => { try { return JSON.parse(s); } catch { return undefined; } };
/** SQLite log. Demo and live use different files, so simulated records can never mix with real ones. */
export class Store {
  private db: DatabaseSync;
  constructor(path: string, readOnly = false) {
    this.db = new DatabaseSync(path, { readOnly }); if (readOnly) return;
    this.db.exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=2000;
      CREATE TABLE IF NOT EXISTS log(id INTEGER PRIMARY KEY, ts INTEGER, level TEXT, area TEXT, message TEXT);
      CREATE TABLE IF NOT EXISTS scenarios(id TEXT, status TEXT, ts INTEGER, symbol TEXT, json TEXT, PRIMARY KEY(id,status));
      CREATE TABLE IF NOT EXISTS alerts(id INTEGER PRIMARY KEY, ts INTEGER, kind TEXT, title TEXT, body TEXT);
      CREATE TABLE IF NOT EXISTS provenance(ts INTEGER, symbol TEXT, name TEXT, value TEXT, source TEXT, method TEXT, event_ts INTEGER);
      CREATE TABLE IF NOT EXISTS sessions(contract TEXT, id TEXT, start INTEGER, json TEXT, saved INTEGER, PRIMARY KEY(contract,id,start));
      CREATE INDEX IF NOT EXISTS prov_ts ON provenance(ts);`);
    const old = nowUs() - 14 * DAY; this.run("DELETE FROM provenance WHERE ts < ?", old); this.run("DELETE FROM log WHERE ts < ?", old - 46 * DAY);
  }
  /** A full disk or a locked file must not stop the analysis. */
  private run(sql: string, ...a: SQLInputValue[]) { try { this.db.prepare(sql).run(...a); } catch (e) { console.error("store:", (e as Error).message); } }
  private rows(sql: string, ...a: SQLInputValue[]): any[] { try { return this.db.prepare(sql).all(...a); } catch { return []; } }
  private batch(f: () => void) { this.run("BEGIN"); f(); this.run("COMMIT"); }
  log(level: "info" | "warn", area: string, message: string) { this.run("INSERT INTO log(ts,level,area,message) VALUES(?,?,?,?)", nowUs(), level, area, redact(message)); }
  logs(n = 200): LogRow[] { return this.rows("SELECT ts,level,area,message FROM log ORDER BY id DESC LIMIT ?", n).map(r => ({ ...r })); }
  saveScenario(s: Scenario) { this.run("INSERT OR REPLACE INTO scenarios VALUES(?,?,?,?,?)", s.id, s.status, s.updatedAt, s.symbol, JSON.stringify(s)); }
  scenarios(n = 100): Scenario[] { return this.rows("SELECT json FROM scenarios ORDER BY ts DESC LIMIT ?", n).map(r => tryJson(r.json)).filter(Boolean); }
  saveAlert(a: AlertEvent) { this.run("INSERT INTO alerts(ts,kind,title,body) VALUES(?,?,?,?)", a.ts, a.kind, a.title, a.body); }
  /** One sample per minute of every displayed value with its source and formula. */
  saveProvenance(items: ProvenanceItem[], symbol: Sym, ts: number) { this.batch(() => { for (const i of items) this.run("INSERT INTO provenance VALUES(?,?,?,?,?,?,?)", ts, symbol, i.id, i.value, i.source, i.method, i.eventTime); }); }
  provenanceCount(): number { return this.rows("SELECT COUNT(*) n FROM provenance")[0]?.n ?? 0; }
  saveSessions(r: Range[], contract: string, ts = nowUs()) { this.batch(() => { for (const x of r) this.run("INSERT OR REPLACE INTO sessions VALUES(?,?,?,?,?)", contract, x.id, x.start, JSON.stringify(x), ts); }); }
  /** Finished sessions of the same contract only: prices of different expiries must not be compared.
   *  `before` = where the coming data starts. A range that was still open then stays "complete" only if nothing was missed. */
  sessions(contract: string, before: number): Range[] {
    const r = this.rows("SELECT json, saved FROM sessions WHERE contract=? AND start>? AND start<? ORDER BY start", contract, before - 16 * DAY, before), lastSaved = Math.max(0, ...r.map(x => x.saved));
    return r.flatMap(x => { const v: Range | undefined = tryJson(x.json); if (!v) return []; if (v.end > lastSaved && lastSaved < before - 120 * SEC) v.complete = false; return [v]; });
  }
  close() { try { this.db.close(); } catch { /* already closed */ } }
}
