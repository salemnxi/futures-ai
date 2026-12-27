import { BrowserWindow, IpcMainEvent, IpcMainInvokeEvent, Menu, Notification, Tray, UtilityProcess, app, dialog, ipcMain, nativeImage, powerMonitor, screen, session, shell, utilityProcess } from "electron";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { AlertEvent, SYMBOLS, Sym } from "../core/types";
import { loadToken } from "../services/bridge";
import type { Output } from "../services/hub";
import { parseLevels } from "../services/levelimport";
import { AppPaths } from "../services/paths";
import { loadReports } from "../services/reports";
import { SECRETS, SecretID } from "../services/names";
import { loadSettings, parseSettings, saveSettings } from "../services/settings";
import type { AppState, Commands, FromEngine, Requests, ToEngine, WindowName } from "./ipc";

const APP_ID = "com.futures-ai.app", here = __dirname, icon = join(here, "assets", process.platform === "win32" ? "icon.ico" : "icon.png");
app.setAppUserModelId(APP_ID);
// The app talks only to its own sources, so Chromium does not fetch parts for itself.
app.commandLine.appendSwitch("disable-component-update"); app.commandLine.appendSwitch("disable-background-networking");
// Chromium's own files stay out of the roaming folder that holds the settings.
app.setPath("userData", process.env.FUTURES_HOME ? join(AppPaths.root, "window") : join(process.env.LOCALAPPDATA ?? app.getPath("appData"), "FuturesAI"));
if (!app.requestSingleInstanceLock()) app.exit(0);

const state: AppState = { symbol: "GC", pressureWindow: 5, settings: loadSettings(), simulating: false, keys: {} };
// Simulation runs only after the user starts it, and never survives a restart.
if (state.settings.source === "demo") state.settings.source = "none";

const windows = new Map<WindowName, BrowserWindow>(), SHAPE: Record<WindowName, { title: string; size: [number, number]; min: [number, number] }> = {
  main: { title: "Futures AI", size: [1080, 940], min: [980, 560] }, details: { title: "التفاصيل", size: [940, 680], min: [820, 480] }, settings: { title: "الإعدادات", size: [700, 640], min: [700, 480] },
};
let out: Output | undefined, tray: Tray | undefined, engine: UtilityProcess | undefined, gen = 0, quitting = false, restarts: number[] = [];
const pushState = () => { for (const w of windows.values()) w.webContents.send("state", state); };
const pushOutput = () => { for (const w of windows.values()) if (w.isVisible() && !w.isMinimized()) w.webContents.send("output", out); };

function open(name: WindowName) {
  const old = windows.get(name); if (old) { if (old.isMinimized()) old.restore(); old.show(); old.focus(); return; }
  const s = SHAPE[name], area = screen.getPrimaryDisplay().workAreaSize, min = [Math.min(s.min[0], area.width), Math.min(s.min[1], area.height)];
  const w = new BrowserWindow({
    title: s.title, width: Math.min(s.size[0], area.width), height: Math.min(s.size[1], area.height), minWidth: min[0], minHeight: min[1], useContentSize: false, show: false, backgroundColor: "#F5F5F3", icon, autoHideMenuBar: true,
    webPreferences: { preload: join(here, "preload.cjs"), sandbox: true, contextIsolation: true, nodeIntegration: false, devTools: !app.isPackaged, spellcheck: false },
  });
  windows.set(name, w); w.removeMenu(); w.on("page-title-updated", e => e.preventDefault()); w.once("ready-to-show", () => w.show());
  w.webContents.setWindowOpenHandler(() => ({ action: "deny" })); w.webContents.on("will-navigate", e => e.preventDefault());
  for (const e of ["show", "restore"] as const) w.on(e as "show", () => w.webContents.send("output", out));
  w.on("close", e => { if (name !== "main" || quitting) return; e.preventDefault(); w.hide(); explainTray(); });
  w.on("closed", () => windows.delete(name)); void w.loadFile(join(here, "index.html"), { query: { w: name } });
}
/** Closing the window keeps the alerts running. Said once, because nothing on the screen shows it. */
function explainTray() {
  if (state.settings.trayNotice) return; state.settings.trayNotice = true; save();
  notify("Futures AI ما زال يعمل", "التنبيهات مستمرة. لفتحه أو إنهائه استخدم أيقونته بجوار الساعة.", true);
}
function save(): boolean { try { saveSettings(state.settings); return true; } catch (e) { dialog.showErrorBox("تعذر حفظ الإعدادات", (e as Error).message); return false; } }

const shown = new Set<Notification>();
function notify(title: string, body: string, silent: boolean, symbol?: Sym) {
  if (!Notification.isSupported()) return;
  // Kept until it goes away: a collected notification loses its click.
  const n = new Notification({ title, body, silent, icon: nativeImage.createFromPath(join(here, "assets", "icon.png")) }); shown.add(n); if (shown.size > 50) shown.delete(shown.values().next().value!);
  n.on("click", () => { if (symbol) { state.symbol = symbol; pushState(); } open("main"); }); n.on("close", () => shown.delete(n)); n.show();
}
const alert = (a: AlertEvent) => notify(a.title, a.body, a.kind !== "scenarioReady" && a.kind !== "dataLoss", a.symbol);

const waiting = new Map<number, (v: unknown) => void>(); let ticket = 0;
const post = (m: ToEngine) => engine?.postMessage(m);
/** Resolves with undefined when the engine process stopped before answering. */
type Ask = { t: "setKey"; id: SecretID; value: string } | { t: "removeKey"; id: SecretID } | { t: "log" };
const askEngine = <T>(m: Ask) => new Promise<T | undefined>(done => { if (!engine) return done(undefined); const n = ++ticket; waiting.set(n, done as (v: unknown) => void); post({ ...m, n } as ToEngine); });
function restart() { out = undefined; pushOutput(); post({ t: "apply", settings: state.simulating ? { ...state.settings, source: "demo" } : state.settings, gen: ++gen }); }
function startEngine() {
  const p = engine = utilityProcess.fork(join(here, "engine.cjs"), [], { serviceName: "Futures AI engine" });
  p.on("message", (m: FromEngine) => {
    if (m.t === "out") { if (m.gen === gen) { out = m.o; pushOutput(); } } else if (m.t === "alert") alert(m.a); else if (m.t === "keys") { state.keys = m.keys; pushState(); }
    else if (m.t === "answer") { waiting.get(m.n)?.(m.v); waiting.delete(m.n); } else p.kill();
  });
  p.on("exit", () => {
    for (const f of waiting.values()) f(undefined); waiting.clear(); if (engine !== p) return; engine = undefined; out = undefined; pushOutput(); if (quitting) return app.quit();
    // Comes back by itself after a crash, but does not loop for ever.
    const n = Date.now(); restarts = [...restarts.filter(t => n - t < 600_000), n]; if (restarts.length <= 5) { setTimeout(startEngine, 1000 * restarts.length); return; }
    dialog.showErrorBox("Futures AI", "توقف محرك التحليل أكثر من مرة. أغلق التطبيق وافتحه من جديد."); });
  restart();
}

const commands: { [K in keyof Commands]: (v: Commands[K]) => void } = {
  symbol: v => { if (SYMBOLS.includes(v)) { state.symbol = v; pushState(); } }, pressureWindow: v => { if ([1, 5, 15, 30].includes(v)) { state.pressureWindow = v; pushState(); } },
  simulate: v => { state.simulating = v === true; pushState(); restart(); }, open: v => { if (Object.hasOwn(SHAPE, v)) open(v); },
  link: v => { if (typeof v === "string" && v.startsWith("https://")) void shell.openExternal(v); },
  apply: v => {
    const s = parseSettings(v); if (s.source === "demo") s.source = "none"; s.trayNotice = state.settings.trayNotice; if (s.source !== state.settings.source) state.simulating = false;
    state.settings = s; save(); pushState(); restart();
  },
  dataFolder: () => { AppPaths.ensure(); loadToken(); void shell.openPath(AppPaths.root); }, ready: () => undefined,
};
const requests: { [K in keyof Requests]: (v: Requests[K][0]) => Promise<Requests[K][1]> | Requests[K][1] } = {
  setKey: async v => { if (!SECRETS.includes(v?.id) || typeof v.value !== "string" || v.value.length > 1000) return false; const ok = await askEngine<boolean>({ t: "setKey", id: v.id, value: v.value }) === true; if (ok) restart(); return ok; },
  removeKey: async v => SECRETS.includes(v) && await askEngine<boolean>({ t: "removeKey", id: v }) === true,
  log: async () => await askEngine({ t: "log" }) ?? { rows: [], scenarios: [] }, reports: () => loadReports(),
  levels: async () => {
    const r = await dialog.showOpenDialog({ properties: ["openFile"], filters: [{ name: "CSV", extensions: ["csv", "txt"] }] }); if (r.canceled || !r.filePaths[0]) return undefined;
    try { return { levels: parseLevels(readFileSync(r.filePaths[0], "utf8")) }; } catch (e) { return { error: (e as Error).message }; }
  },
};
const ours = (e: IpcMainEvent | IpcMainInvokeEvent) => e.senderFrame !== null && [...windows.values()].some(w => w.webContents.mainFrame === e.senderFrame);
ipcMain.on("command", (e, k: keyof Commands, v) => {
  if (!ours(e) || !Object.hasOwn(commands, k)) return; if (k === "ready") { e.sender.send("state", state); e.sender.send("output", out); return; }
  try { (commands[k] as (v: unknown) => void)(v); } catch (x) { dialog.showErrorBox("Futures AI", (x as Error).message); }
});
ipcMain.handle("request", (e, k: keyof Requests, v) => { if (!ours(e) || !Object.hasOwn(requests, k)) throw new Error("refused"); return (requests[k] as (v: unknown) => unknown)(v); });

app.on("second-instance", () => open("main")); app.on("window-all-closed", () => undefined);
app.on("before-quit", e => { if (quitting && !engine) return; e.preventDefault(); if (quitting) return; quitting = true; post({ t: "stop" }); if (!engine) app.quit(); setTimeout(() => app.exit(0), 3000).unref(); });
void app.whenReady().then(() => {
  Menu.setApplicationMenu(null); session.defaultSession.setSpellCheckerEnabled(false); session.defaultSession.setPermissionRequestHandler((_w, _p, done) => done(false));
  tray = new Tray(process.platform === "win32" ? icon : nativeImage.createFromPath(icon).resize({ width: 24 })); tray.setToolTip("Futures AI"); tray.on("click", () => open("main"));
  tray.setContextMenu(Menu.buildFromTemplate([{ label: "فتح Futures AI", click: () => open("main") }, { label: "الإعدادات", click: () => open("settings") }, { type: "separator" }, { label: "إنهاء", click: () => app.quit() }]));
  // Windows is about to end the session: write the open sessions first.
  powerMonitor.on("shutdown", () => app.quit()); startEngine(); open("main");
});
