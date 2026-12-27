// Bundles the app into dist. Only the native keyring module stays outside.
import { build } from "esbuild";
import { cpSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
rmSync("dist", { recursive: true, force: true }); mkdirSync("dist/assets", { recursive: true });
const base = { bundle: true, minify: true, legalComments: "none", logLevel: "warning", metafile: true, external: ["electron", "@napi-rs/keyring", "bufferutil", "utf-8-validate"] };
const node = { ...base, platform: "node", target: "node24" };
const built = await Promise.all([
  build({ ...node, format: "cjs", entryPoints: { main: "src/app/main.ts", engine: "src/app/engine-process.ts", preload: "src/app/preload.ts" }, outdir: "dist", outExtension: { ".js": ".cjs" } }),
  // Some bundled packages still call require, which a module does not have by itself.
  build({ ...node, format: "esm", entryPoints: { cli: "src/cli.ts", mcp: "src/mcp.ts" }, outdir: "dist", outExtension: { ".js": ".mjs" }, banner: { js: 'import{createRequire}from"node:module";const require=createRequire(import.meta.url);' } }),
  build({ ...base, platform: "browser", format: "iife", target: "chrome140", entryPoints: { ui: "src/app/ui/index.ts" }, outdir: "dist" }),
]);
for (const f of ["index.html", "style.css"]) cpSync(`src/app/ui/${f}`, `dist/${f}`);
for (const f of ["icon.ico", "icon.png"]) cpSync(`assets/${f}`, `dist/assets/${f}`);
// The licences of the bundled packages ask to be shipped with them.
const packages = new Set(["@napi-rs/keyring", ...built.flatMap(b => Object.keys(b.metafile.inputs)).map(f => /.*node_modules\/((?:@[^/]+\/)?[^/]+)\//.exec(f)?.[1]).filter(Boolean)]);
writeFileSync("dist/THIRD-PARTY.txt", [...packages].sort().map(n => {
  const d = `node_modules/${n}`, p = JSON.parse(readFileSync(`${d}/package.json`, "utf8")), f = readdirSync(d).find(x => /^licen[cs]e/i.test(x)); if (!f && !p.license) throw new Error(`no licence found for ${n}`);
  return `${n} ${p.version} (${p.license})\n\n${f ? readFileSync(`${d}/${f}`, "utf8").trim() : ""}\n`;
}).join(`\n${"-".repeat(80)}\n\n`));
