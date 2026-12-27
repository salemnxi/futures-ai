import { contextBridge, ipcRenderer } from "electron";
import type { Bridge } from "./ipc";

// The only door between a window and the app: named messages, no Node and no Electron objects.
const bridge: Bridge = {
  send: (k, v) => ipcRenderer.send("command", k, v), ask: (k, v) => ipcRenderer.invoke("request", k, v),
  onState: f => { ipcRenderer.on("state", (_e, s) => f(s)); }, onOutput: f => { ipcRenderer.on("output", (_e, o) => f(o)); },
};
contextBridge.exposeInMainWorld("app", bridge);
