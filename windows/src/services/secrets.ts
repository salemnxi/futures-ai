import { Entry } from "@napi-rs/keyring";
import type { SecretID } from "./names";

/** Secrets live only in Windows Credential Manager, on this device, and are never logged or written to files. */
export { SECRETS } from "./names"; export type { SecretID } from "./names";
const SERVICE = "com.futures-ai.app";
export const Secrets = {
  /** An empty value removes the key. Returns false when Windows refused. */
  set(id: SecretID, value: string, service = SERVICE): boolean {
    const v = value.trim(); if (!v) return Secrets.remove(id, service);
    try { new Entry(service, id).setPassword(v); return Secrets.get(id, service) === v; } catch { return false; }
  },
  get(id: SecretID, service = SERVICE): string | undefined { try { return new Entry(service, id).getPassword() || undefined; } catch { return undefined; } },
  has(id: SecretID, service = SERVICE): boolean { return Secrets.get(id, service) !== undefined; },
  remove(id: SecretID, service = SERVICE): boolean { try { new Entry(service, id).deletePassword(); } catch { /* not there */ } return !Secrets.has(id, service); },
};
