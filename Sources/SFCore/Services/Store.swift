import Foundation
import SQLite3

public enum AppPaths {
    /// Overridable so tests never touch the user's data.
    public static var root: URL = {
        if let p = ProcessInfo.processInfo.environment["FUTURES_HOME"] { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FuturesAI")
    }()
    public static func ensure() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    public static var state: URL { root.appendingPathComponent("state.json") }
    public static var backtests: URL { root.appendingPathComponent("backtests") }
    public static var bridgeToken: URL { root.appendingPathComponent("bridge-token") }
    public static var settings: URL { root.appendingPathComponent("settings.json") }
}

/// SQLite log. Demo and live use different files, so simulated records can never mix with real ones.
public final class Store {
    private var db: OpaquePointer?
    private let q = DispatchQueue(label: "store")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw NSError(domain: "Store", code: 1, userInfo: [NSLocalizedDescriptionKey: "تعذر فتح قاعدة البيانات"])
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        for s in ["PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL",
                  "CREATE TABLE IF NOT EXISTS log(id INTEGER PRIMARY KEY, ts INTEGER, level TEXT, area TEXT, message TEXT)",
                  "CREATE TABLE IF NOT EXISTS scenarios(id TEXT, status TEXT, ts INTEGER, symbol TEXT, json TEXT, PRIMARY KEY(id,status))",
                  "CREATE TABLE IF NOT EXISTS alerts(id INTEGER PRIMARY KEY, ts INTEGER, kind TEXT, title TEXT, body TEXT)",
                  "CREATE TABLE IF NOT EXISTS provenance(ts INTEGER, symbol TEXT, name TEXT, value TEXT, source TEXT, method TEXT, event_ts INTEGER)",
                  "CREATE TABLE IF NOT EXISTS sessions(contract TEXT, id TEXT, start INTEGER, json TEXT, saved INTEGER, PRIMARY KEY(contract,id,start))",
                  "CREATE INDEX IF NOT EXISTS prov_ts ON provenance(ts)"] { sqlite3_exec(db, s, nil, nil, nil) }
        prune()
    }
    deinit { sqlite3_close_v2(db) }

    private func run(_ sql: String, _ args: [Any?]) {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        bind(st, args); sqlite3_step(st)
    }
    private func bind(_ st: OpaquePointer?, _ args: [Any?]) {
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case let v as Int64: sqlite3_bind_int64(st, n, v)
            case let v as String: sqlite3_bind_text(st, n, v, -1, Self.transient)
            default: sqlite3_bind_null(st, n)
            }
        }
    }
    private func rows(_ sql: String, _ args: [Any?]) -> [[String]] {
        q.sync {
            var st: OpaquePointer?, out: [[String]] = []
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(st) }
            bind(st, args)
            while sqlite3_step(st) == SQLITE_ROW { out.append((0..<sqlite3_column_count(st)).map { sqlite3_column_text(st, $0).map { String(cString: $0) } ?? "" }) }
            return out
        }
    }
    private func prune() {
        let old = nowNs() - 14 * 86400 * nsPerSec
        run("DELETE FROM provenance WHERE ts < ?", [old]); run("DELETE FROM log WHERE ts < ?", [old - 46 * 86400 * nsPerSec])
    }

    public struct LogRow: Identifiable, Sendable { public var id: String, ts: Int64, level: String, area: String, message: String }
    public func log(_ level: String, _ area: String, _ message: String) {
        let m = Redact.clean(message); q.async { self.run("INSERT INTO log(ts,level,area,message) VALUES(?,?,?,?)", [nowNs(), level, area, m]) }
    }
    public func logs(_ n: Int = 200) -> [LogRow] {
        rows("SELECT id,ts,level,area,message FROM log ORDER BY id DESC LIMIT ?", [Int64(n)]).map { LogRow(id: $0[0], ts: Int64($0[1]) ?? 0, level: $0[2], area: $0[3], message: $0[4]) }
    }
    public func save(_ s: Scenario) {
        guard let j = try? JSONEncoder().encode(s) else { return }
        q.async { self.run("INSERT OR REPLACE INTO scenarios VALUES(?,?,?,?,?)", [s.id, s.status.rawValue, s.updatedAt, s.symbol.rawValue, String(decoding: j, as: UTF8.self)]) }
    }
    public func scenarios(_ n: Int = 100) -> [Scenario] {
        rows("SELECT json FROM scenarios ORDER BY ts DESC LIMIT ?", [Int64(n)]).compactMap { try? JSONDecoder().decode(Scenario.self, from: Data($0[0].utf8)) }
    }
    public func save(_ a: AlertEvent) { q.async { self.run("INSERT INTO alerts(ts,kind,title,body) VALUES(?,?,?,?)", [a.ts, a.kind.rawValue, a.title, a.body]) } }
    /// One sample per minute of every displayed value with its source and formula.
    public func save(_ items: [ProvenanceItem], symbol: Symbol, ts: Int64) {
        q.async {
            sqlite3_exec(self.db, "BEGIN", nil, nil, nil)
            for i in items { self.run("INSERT INTO provenance VALUES(?,?,?,?,?,?,?)", [ts, symbol.rawValue, i.id, i.value, i.source, i.method, i.eventTime]) }
            sqlite3_exec(self.db, "COMMIT", nil, nil, nil)
        }
    }
    public func provenanceCount() -> Int { Int(rows("SELECT COUNT(*) FROM provenance", []).first?.first ?? "") ?? 0 }
    public func save(_ r: [SessionEngine.Range], contract: String, ts: Int64 = nowNs()) {
        q.async { for x in r { if let j = try? JSONEncoder().encode(x) { self.run("INSERT OR REPLACE INTO sessions VALUES(?,?,?,?,?)", [contract, x.id, x.start, String(decoding: j, as: UTF8.self), ts]) } } }
    }
    /// Finished sessions of the same contract only: prices of different expiries must not be compared.
    /// `before` = where the coming data starts. A range that was still open then stays "complete" only if nothing was missed.
    public func sessions(contract: String, before: Int64) -> [SessionEngine.Range] {
        let r = rows("SELECT json, saved FROM sessions WHERE contract=? AND start>? AND start<? ORDER BY start", [contract, before - 16 * 86400 * nsPerSec, before])
        let lastSaved = r.compactMap { Int64($0[1]) }.max() ?? 0
        return r.compactMap { row in
            guard var x = try? JSONDecoder().decode(SessionEngine.Range.self, from: Data(row[0].utf8)) else { return nil }
            if x.end > lastSaved, lastSaved < before - 120 * nsPerSec { x.complete = false }
            return x
        }
    }
    public func flush() { q.sync {} }
}
