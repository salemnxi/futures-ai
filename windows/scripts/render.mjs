// npm run render -- <folder>
import { build } from "esbuild"; import { spawnSync } from "node:child_process"; import { mkdtempSync } from "node:fs"; import { tmpdir } from "node:os"; import { join } from "node:path"; import electron from "electron";
await build({ entryPoints: ["test/render.ts"], outfile: "build/render.cjs", bundle: true, platform: "node", format: "cjs", target: "node24", external: ["electron", "@napi-rs/keyring", "bufferutil", "utf-8-validate"], logLevel: "warning" });
process.exit(spawnSync(electron, [...(process.getuid?.() === 0 ? ["--no-sandbox"] : []), "build/render.cjs", process.argv[2] ?? "build/screens"], { stdio: "inherit", env: { ...process.env, FUTURES_HOME: mkdtempSync(join(tmpdir(), "futures-")) } }).status ?? 1);
