import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { AddressInfo, Socket, connect, createServer } from "node:net";
import WebSocket from "ws";
import { DBNConverter, DBNDecoder } from "../src/core/dbn";
import { SEC, nowUs } from "../src/core/time";
import { FeedState, MarketEvent, SourceInfo } from "../src/core/types";
import { BridgeServer } from "../src/services/bridge";
import { DatabentoFeed } from "../src/services/databento";
import { sink, until, wait } from "./util";

/** Builds DBN bytes the way Databento documents them, so the decoder is tested without their service. */
const u8 = (...v: number[]) => Buffer.from(v), u16 = (v: number) => { const b = Buffer.alloc(2); b.writeUInt16LE(v); return b; }, u32 = (v: number) => { const b = Buffer.alloc(4); b.writeUInt32LE(v); return b; }, i64 = (v: bigint | number) => { const b = Buffer.alloc(8); b.writeBigInt64LE(BigInt(v)); return b; }, u64 = (v: bigint) => { const b = Buffer.alloc(8); b.writeBigUInt64LE(v); return b; };
const hd = (r: number, size: number, inst: number, ns: bigint) => Buffer.concat([u8(size / 4, r), u16(1), u32(inst), i64(ns)]), px = (p: number) => i64(Math.round(p * 1e9)), ch = (s: string) => s.charCodeAt(0), pad = (s: string, n: number) => Buffer.concat([Buffer.from(s), Buffer.alloc(n - s.length)]);
const meta = Buffer.concat([Buffer.from("DBN"), u8(3), u32(12), Buffer.alloc(12)]);
const trade = (inst: number, p: number, z: number, side: string, ns: bigint) => Buffer.concat([hd(0, 48, inst, ns), px(p), u32(z), u8(ch("T"), ch(side), 0x80, 0), i64(ns + 1000n), u32(0), u32(1)]);
const mbo = (inst: number, act: string, side: string, id: bigint, p: number, z: number, flags: number, ns: bigint) => Buffer.concat([hd(0xa0, 56, inst, ns), u64(id), px(p), u32(z), u8(flags, 0, ch(act), ch(side)), i64(ns + 1000n), u32(0), u32(1)]);
const map = (inst: number, a: string, b: string) => Buffer.concat([hd(0x16, 176, inst, 0n), u8(0), pad(a, 71), u8(0), pad(b, 71), i64(0), i64(0)]);
const settle = (inst: number, p: number) => Buffer.concat([hd(0x18, 80, inst, 1000n), i64(1), i64(1), px(p), i64(0), u32(0), u32(0), u16(3), u16(0), u8(1, 0), Buffer.alloc(18)]);

test("DBN decodes in small chunks, exactly", () => {
  const ns = 1797433200123456789n, big = 18446744073709551000n;
  const all = Buffer.concat([meta, trade(5, 1234.5, 3, "B", ns), mbo(5, "A", "A", 77n, 1235, 4, 0xa0, 11000n), map(5, "GC.v.0", "GCG7"), settle(5, 1200), trade(5, 1234.55, 1, "A", 12000n), trade(5, 1234.4, 1, "N", 13000n), mbo(5, "A", "B", big, 1234, 1, 0x80, 14000n), mbo(5, "A", "B", big + 1n, 1234, 1, 0x80, 14000n)]);
  const d = new DBNDecoder(), c = new DBNConverter("GC", false), e: MarketEvent[] = [], maps: string[] = [];
  for (let i = 0; i < all.length; i += 7) d.feed(all.subarray(i, i + 7), (_, r) => { if (r.r === "mapping") maps.push(`${r.input}>${r.output}`); const x = c.convert(r); if (x) e.push(x); });
  assert.deepEqual(maps, ["GC.v.0>GCG7"]); assert.equal(e.length, 6); assert.equal(c.rejected, 1, "off-tick price is rejected, not rounded"); assert.deepEqual(e[0], { k: "trade", price: 12345, size: 3, agg: "buy", ts: Number(ns / 1000n), recv: Number((ns + 1000n) / 1000n), last: true, snap: false });
  assert.ok(e[1].k === "order" && e[1].id === 77 && e[1].side === "A" && e[1].price === 12350 && e[1].size === 4 && e[1].snap && e[1].last); assert.ok(e[2].k === "settlement" && e[2].price === 12000); assert.ok(e[3].k === "trade" && e[3].agg === "unknown", "unknown side stays unknown");
  assert.ok(e[4].k === "order" && e[5].k === "order" && e[4].id === big.toString() && e[4].id !== e[5].id, "large ids stay distinct");
});
test("other files are refused", () => assert.throws(() => new DBNDecoder().feed(Buffer.from([0x28, 0xb5, 0x2f, 0xfd, 0, 0, 0, 0]), () => {})));

/** Stand-in for the Databento gateway: same handshake, on loopback. */
async function gateway(key: string, payload: Buffer, closeFirst = false) {
  const g = { conns: 0, subs: [] as string[], port: 0, close() { for (const s of live) s.destroy(); srv.close(); } }, live: Socket[] = [];
  const srv = createServer(s => {
    g.conns++; live.push(s); s.on("error", () => {}); s.write("lsg_version=0.5\ncram=abc123\n"); let b = "";
    s.on("data", d => { b += d; for (let i; (i = b.indexOf("\n")) >= 0;) { const l = b.slice(0, i); b = b.slice(i + 1);
      if (l.startsWith("auth=")) s.write(l.startsWith(`auth=${createHash("sha256").update(`abc123|${key}`).digest("hex")}-${key.slice(-5)}|dataset=GLBX.MDP3|encoding=dbn|`) ? "success=1|session_id=9\n" : "success=0|error=Authentication failed.\n");
      else if (l.startsWith("start_session")) { if (closeFirst && g.conns === 1) s.end(payload); else s.write(payload); } else g.subs.push(l); } });
  }); await new Promise<void>(r => srv.listen(0, "127.0.0.1", r)); g.port = (srv.address() as AddressInfo).port; return g;
}
const KEY = "db-TESTKEYTESTKEYTESTKEYTESTKE12";
test("Databento session, catch-up and reconnect", async () => {
  const n = BigInt(Date.now()) * 1_000_000n, g = await gateway(KEY, Buffer.concat([meta, map(5, "GC.v.0", "GCG7"), mbo(5, "A", "B", 1n, 1000, 5, 0xa0, n), trade(5, 1000.1, 2, "B", n)]), true), f = new DatabentoFeed(KEY, { host: "127.0.0.1", port: g.port });
  let trades = 0, gaps = 0, src: SourceInfo | undefined; const back: boolean[] = [], states: FeedState[] = [];
  f.start(sink({ events: (s, x) => { for (const e of x) if (s === "GC") { if (e.k === "trade") { assert.equal(e.price, 10001); trades++; } if (e.k === "gap") gaps++; if (e.k === "backfill") back.push(e.on); } }, state: s => states.push(s), source: (s, i) => { if (s === "GC") src = i; } }));
  await until(() => trades === 2, 15); f.stop(); g.close(); assert.deepEqual(src, { provider: "Databento", contract: "GCG7", kind: "live", hasMBO: true }); assert.ok(gaps >= 1); assert.deepEqual(back.slice(0, 3), [true, false, true]); assert.equal(g.conns, 2); assert.ok(states.some(s => s.s === "connected"));
  assert.ok(g.subs.some(s => s.startsWith("schema=mbo|stype_in=continuous|symbols=GC.v.0,NQ.v.0|snapshot=1"))); assert.ok(g.subs.some(s => s.startsWith("schema=trades") && /\|start=\d{19}$/.test(s))); assert.ok(!g.subs.join().includes(KEY));
});
test("a rejected key is not retried", async () => {
  const g = await gateway("db-OTHERKEYOTHERKEYOTHERKEYOTHER", Buffer.alloc(0)), f = new DatabentoFeed(KEY, { host: "127.0.0.1", port: g.port }); let why = ""; f.start(sink({ state: s => { if (s.s === "failed") why = s.detail ?? ""; } })); await until(() => why !== "", 5); assert.match(why, /Authentication/); await wait(2.5); assert.equal(g.conns, 1); f.stop(); g.close();
});

const token = "ab".repeat(32);
async function bridge(p: Parameters<typeof sink>[0]) { const b = new BridgeServer(0, token); b.start(sink(p)); await until(() => !!b.address); return { b, port: b.address!.port }; }
const open = async (port: number) => { const w = new WebSocket(`ws://127.0.0.1:${port}/`); await new Promise((r, j) => { w.once("open", r); w.once("error", j); }); return w; };
test("add-on session on the local bridge", async () => {
  const all: MarketEvent[] = []; let info: SourceInfo | undefined; const { b, port } = await bridge({ events: (_, e) => all.push(...e), source: (_, i) => { info = i; } }), w = await open(port), n = `${nowUs()}000`;
  assert.equal(b.address!.address, "127.0.0.1", "never reachable from another computer"); w.send(`{"type":"hello","token":"${token}","source":"Bookmap","symbol":"GC","contract":"GCG7","tick":0.1,"delayed":false,"mbo":true}`);
  w.send(`{"type":"batch","seq":0,"events":[["o",${n},"A","8123456789012","B",1000.1,5],["o",${n},"A",9007199254740993,"B",1000.1,5],["o",${n},"A",9007199254740992,"B",1000.1,5],["s",${n}],["t",${n},1000.1,2,"S"],["t",${n},1000.13,2,"S"],["t",${n},1000.2,-4,"B"],["x",1]]}`); w.send(`{"type":"batch","seq":2,"events":[["h",${n}]]}`);
  await until(() => all.some(e => e.k === "gap"), 5); assert.deepEqual(info, { provider: "Bookmap", contract: "GCG7", kind: "live", hasMBO: true }); const tr = all.filter(e => e.k === "trade"); assert.equal(tr.length, 1, "off-tick and negative sizes are rejected"); assert.ok(tr[0].k === "trade" && tr[0].price === 10001 && tr[0].agg === "sell");
  assert.deepEqual(all.flatMap(e => e.k === "order" ? [e.id] : []), [8123456789012, "9007199254740993", "9007199254740992"]); w.terminate(); await until(() => all.filter(e => e.k === "gap").length === 2, 5); b.stop();
});
test("the bridge refuses a wrong token and web pages", async () => {
  let count = 0; const { b, port } = await bridge({ events: (_, e) => { count += e.length; } }), w = await open(port), closed = new Promise(r => w.once("close", r)); w.on("error", () => {}); w.send(`{"type":"hello","token":"nope","symbol":"GC","tick":0.1}`); await closed;
  // Raw handshakes: the same request with and without Origin, so the header alone decides.
  const shake = (origin: string) => new Promise<string>((r, j) => { const s = connect(port, "127.0.0.1", () => s.write(`GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n${origin}\r\n`)); s.once("data", d => { r(d.toString()); s.destroy(); }); s.once("error", j); });
  assert.match(await shake(""), / 101 /); assert.doesNotMatch(await shake("Origin: https://evil.example\r\n"), / 101 /); assert.equal(count, 0); b.stop();
});
test("events from the future and nonsense are dropped", async () => { const { parseEvent } = await import("../src/services/bridge"), n = nowUs(); assert.equal(parseEvent(["h", (n + 120 * SEC) * 1000], "GC", n, false), undefined); assert.equal(parseEvent(["o", n * 1000, "X", 1, "B", 1000, 1], "GC", n, false), undefined); assert.equal(parseEvent("t", "GC", n, false), undefined); });
