// Bundles test/*.test.ts and runs them with node's test runner. Names can be given: npm test -- golden-engine
import { build } from "esbuild";
import { readdirSync, rmSync } from "node:fs";
import { spawnSync } from "node:child_process";
const want = process.argv.slice(2), files = readdirSync("test").filter(f => f.endsWith(".test.ts") && (!want.length || want.some(w => f.includes(w))));
// One folder per run, so runs can go side by side.
const out = `build/test-${process.pid}`;
await build({ entryPoints: files.map(f => `test/${f}`), outdir: out, outExtension: { ".js": ".mjs" }, bundle: true, platform: "node", format: "esm", target: "node24", sourcemap: "inline", packages: "external", logLevel: "warning" });
const r = spawnSync(process.execPath, ["--enable-source-maps", "--test", "--test-reporter=spec", "--test-concurrency=4", ...files.map(f => `${out}/${f.replace(".ts", ".mjs")}`)], { stdio: "inherit" });
rmSync(out, { recursive: true, force: true }); process.exit(r.status ?? 1);
