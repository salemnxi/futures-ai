import { Sym } from "../../core/types";
import type { SecretID } from "../../services/names";
import type { WindowName } from "../ipc";
import { D, DetailTab, detailsView } from "./details-view";
import { draw } from "./dom";
import { mainView } from "./main-view";
import { M, bridge } from "./parts";
import { setKey, settingsAct, settingsChange, settingsInput, settingsView, syncDraft } from "./settings-view";

const which = (new URLSearchParams(location.search).get("w") ?? "main") as WindowName, root = document.getElementById("app")!;
const view = { main: mainView, details: detailsView, settings: settingsView }[which];
let queued = false;
const paint = () => { queued = false; if (M.state && !document.hidden) draw(root, view()); };
/** Several changes in one frame cost one redraw. */
const refresh = () => { if (!queued) { queued = true; requestAnimationFrame(paint); } };
async function load() { if (D.tab === "log") D.log = await bridge.ask("log", null); else if (D.tab === "tests") D.reports = await bridge.ask("reports", null); }
async function act(a: string, v: string) {
  if (which === "settings" && await settingsAct(a, v)) return;
  switch (a) {
    case "symbol": bridge.send("symbol", v as Sym); break; case "pressureWindow": bridge.send("pressureWindow", Number(v)); break; case "simulate": bridge.send("simulate", v === "on"); break;
    case "open": bridge.send("open", v as WindowName); break; case "link": if (v) bridge.send("link", v); break;
    case "tab": D.tab = v as DetailTab; await load(); break; case "refresh": await load(); break;
    case "useReport": { const r = D.reports.find(x => x.id === v); if (r) { const s = structuredClone(M.state.settings); s.configs[r.symbol] = { ...r.config, requireBook: true }; bridge.send("apply", s); } }
  }
}
root.addEventListener("click", e => { const b = (e.target as Element).closest<HTMLElement>("[data-act]"); if (b) void act(b.dataset.act!, b.dataset.v ?? "").finally(refresh); });
root.addEventListener("change", e => { const b = e.target as HTMLInputElement; if (b.dataset.change) { settingsChange(b.dataset.change, b.dataset.v ?? "", b.checked); refresh(); } });
root.addEventListener("input", e => { const b = e.target as HTMLInputElement; if (b.dataset.input) { settingsInput(b.dataset.input, b.value.trim()); refresh(); } });
root.addEventListener("submit", e => { e.preventDefault(); const f = e.target as HTMLFormElement; if (f.dataset.submit === "setKey") void setKey(f.dataset.v as SecretID, f.querySelector("input")!).finally(refresh); });
bridge.onState(s => { M.state = s; if (which === "settings") syncDraft(); refresh(); });
bridge.onOutput(o => { M.out = o; refresh(); });
document.addEventListener("visibilitychange", refresh);
// Countdowns move even when no new data comes.
setInterval(refresh, 500); bridge.send("ready", null);
