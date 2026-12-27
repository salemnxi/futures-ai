export type Fetch = (url: string, init?: RequestInit) => Promise<Response>;
let impl: Fetch = (u, i) => fetch(u, i);
/** The app passes Electron's network stack, which follows the proxy settings of Windows. */
export const setFetch = (f: Fetch) => { impl = f; };
export const http: Fetch = (u, i) => impl(u, i);
export type Json = Record<string, any>;
/** Status 0 = no answer. The body is undefined when it is not JSON. */
export async function getJson(url: string, headers: Record<string, string> = {}, seconds = 15): Promise<{ code: number; body?: Json }> {
  try { const r = await http(url, { headers, signal: AbortSignal.timeout(seconds * 1000) }), t = await r.text(); return { code: r.status, body: object(t) }; } catch { return { code: 0 }; }
}
export function object(t: string): Json | undefined { try { const o = JSON.parse(t.replace(/^\uFEFF/, "")); return o && typeof o === "object" ? o : undefined; } catch { return undefined; } }
