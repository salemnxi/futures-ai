import { net } from "electron";
import { setFetch } from "../services/http";
import { Hub } from "../services/hub";
import { SECRETS, Secrets } from "../services/secrets";
import { AppSettings } from "../services/settings";
import type { AppState, FromEngine, ToEngine } from "./ipc";

// Runs the hub away from the windows. Keys are read here and never sent to a window.
setFetch((u, i) => net.fetch(u, i));
const send = (m: FromEngine) => process.parentPort.postMessage(m);
const keys = () => send({ t: "keys", keys: Object.fromEntries(SECRETS.map(s => [s, Secrets.has(s)])) as AppState["keys"] });
let hub: Hub | undefined, gen = 0;
function apply(s: AppSettings) {
  if (hub) return hub.apply(s);
  hub = new Hub(s); hub.onOutput = o => send({ t: "out", o, gen }); hub.onNotify = a => send({ t: "alert", a }); hub.start();
}
process.parentPort.on("message", ({ data }: { data: ToEngine }) => {
  switch (data.t) {
    case "apply": gen = data.gen; apply(data.settings); break;
    case "setKey": { const ok = Secrets.set(data.id, data.value); keys(); send({ t: "answer", n: data.n, v: ok }); break; }
    case "removeKey": { const ok = Secrets.remove(data.id); keys(); send({ t: "answer", n: data.n, v: ok }); break; }
    case "log": send({ t: "answer", n: data.n, v: { rows: hub?.store?.logs(80) ?? [], scenarios: hub?.store?.scenarios(30) ?? [] } }); break;
    case "stop": hub?.stop(); send({ t: "stopped" });
  }
});
keys();
