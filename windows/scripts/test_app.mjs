// Uses the real app like a person would: node scripts/test_app.mjs <app file> [arguments for the app]
// Works on a separate data folder. The key test stores a made-up key and removes it again: set FUTURES_TEST_KEYS=1 to include it.
import assert from "node:assert/strict"; import { execFileSync, spawn } from "node:child_process"; import { existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs"; import { tmpdir } from "node:os"; import { join } from "node:path"; import WebSocket from "ws";
const [exe, ...args] = process.argv.slice(2), home = process.env.FUTURES_HOME ?? mkdtempSync(join(tmpdir(), "futures-")), port = 47000 + process.pid % 700, pause = ms => new Promise(r => setTimeout(r, ms));
const start = () => spawn(exe, [...args, `--remote-debugging-port=${port}`], { env: { ...process.env, FUTURES_HOME: home, ...(process.env.APP_HOME && { FUTURES_HOME: process.env.APP_HOME }) }, stdio: "ignore" });
async function until(what, f, seconds = 60) { for (const end = Date.now() + seconds * 1000; ;) { let v; try { v = await f(); } catch { /* not yet */ } if (v) return v; if (Date.now() > end) throw new Error(`timed out: ${what}`); await pause(250); } }
const pages = async () => (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).filter(p => p.type === "page");
async function page(w) {
  const t = await until(`window ${w}`, async () => (await pages()).find(p => p.url.endsWith(`w=${w}`))), s = new WebSocket(t.webSocketDebuggerUrl); await new Promise((y, n) => { s.on("open", y); s.on("error", n); }); let id = 0;
  const call = (method, params = {}) => new Promise((y, n) => { const i = ++id, f = d => { const m = JSON.parse(d); if (m.id !== i) return; s.off("message", f); m.error ? n(new Error(m.error.message)) : y(m.result); }; s.on("message", f); s.send(JSON.stringify({ id: i, method, params })); });
  const run = async e => { const r = await call("Runtime.evaluate", { expression: e, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description); return r.result.value; };
  return { run, has: t => until(`"${t}" in ${w}`, () => run(`document.body.innerText.includes(${JSON.stringify(t)})`)), click: q => until(`${q} in ${w}`, () => run(`(()=>{const b=document.querySelector(${JSON.stringify(q)});if(!b||b.disabled)return false;b.click();return true})()`)),
    shot: async n => { if (process.env.SHOTS) writeFileSync(join(process.env.SHOTS, `${n}.png`), Buffer.from((await call("Page.captureScreenshot")).data, "base64")); }, close: () => call("Page.close"), quit: () => Promise.race([call("Browser.close").catch(() => {}), new Promise(r => s.on("close", r))]) };
}
const state = () => JSON.parse(readFileSync(join(home, "state.json"), "utf8")), settings = () => JSON.parse(readFileSync(join(home, "settings.json"), "utf8")), ok = t => console.log("✓", t);
const ended = p => Promise.race([new Promise(r => p.exitCode !== null ? r(true) : p.on("exit", () => r(true))), pause(15000)]).then(v => assert(v, "the app did not end"));

let p = start(); process.on("exit", () => { if (p.exitCode === null) p.kill(); });
let m = await page("main"); await m.has("سعر مرجعي مجاني"); await until("state", () => state().mode === "free_reference"); assert(state().markets.every(x => x.price === undefined && !x.scenario)); await m.shot("start"); ok("starts with the free source: no contract price, no scenario");
await m.click('[data-act="open"][data-v="settings"]'); const s = await page("settings"); await s.has("المفاتيح"); await s.shot("settings"); assert.equal(await s.run("typeof require + typeof process"), "undefinedundefined"); ok("settings open, and a window has no access to Node");
if (process.env.FUTURES_TEST_KEYS) {
  await s.run(`(()=>{const f=document.querySelector('form[data-v="goldAPI"]');f.querySelector("input").value="test-key-123456";f.requestSubmit()})()`); await until("saved", () => s.run(`document.querySelector('#k-goldAPI').placeholder==="محفوظ"`), 15);
  for (const f of ["settings.json", "state.json"]) assert(!existsSync(join(home, f)) || !readFileSync(join(home, f), "utf8").includes("test-key-123456")); await s.click('form[data-v="goldAPI"] [data-act="removeKey"]'); await until("removed", () => s.run(`document.querySelector('#k-goldAPI').placeholder!=="محفوظ"`), 15); ok("a key is stored by Windows and removed again");
}
await s.click('[data-act="settingsTab"][data-v="3"]'); await s.click('[data-v="sessionBreak"]'); await s.click('[data-act="save"]'); await until("saved settings", () => !settings().alerts.includes("sessionBreak")); ok("settings are saved");
await m.click('[data-act="simulate"]'); await m.has("أسعار وهمية لتجربة التطبيق"); await until("simulation", () => state().mode === "simulated" && state().markets.every(x => x.price > 0 && x.quality.ok), 90); await m.has("محاكاة تعمل"); await m.shot("simulation"); assert.equal(settings().source, "free"); ok("simulation runs only on request and is marked");
await m.click('[data-v="NQ"]'); await m.has("ناسداك، سعر وهمي"); await m.click('[data-act="open"][data-v="details"]'); const d = await page("details"); await d.has("توزيع حجم اليوم"); await d.click('[data-v="log"]'); await d.has("بدء التشغيل: محاكاة تجريبية"); await d.shot("details"); ok("details and the log");
if (process.env.HOLD) await pause(Number(process.env.HOLD) * 1000);
const second = start(); await ended(second); assert((await pages()).length === 3); ok("a second start does not open a second copy");
for (const x of [d, s]) await x.close();
// The close button, as Windows sends it.
const press = () => process.platform === "win32" ? execFileSync("powershell", ["-NoProfile", "-Command", `if (-not (Get-Process -Id ${p.pid}).CloseMainWindow()) { exit 1 }`]) : execFileSync("python3", ["scripts/close_x11.py", "Futures AI"]);
const before = state().generatedAt; press(); await until("notice", () => settings().trayNotice, 10); await pause(2500); assert(state().generatedAt > before && p.exitCode === null); assert.equal(await m.run("document.visibilityState"), "hidden"); ok("closing the window keeps the app watching");
await ended(start()); await until("window back", () => m.run('document.visibilityState === "visible"'), 10); ok("starting it again brings the window back"); await m.quit(); await ended(p); ok("quits");
p = start(); m = await page("main"); await m.has("سعر مرجعي مجاني"); await until("state", () => state().mode === "free_reference"); assert(!await m.run("document.body.innerText.includes('أسعار وهمية لتجربة التطبيق')")); await m.quit(); await ended(p); ok("simulation does not survive a restart"); process.exit(0);
