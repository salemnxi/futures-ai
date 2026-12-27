import { ExternalLevel } from "../core/types";

/** Levels the user exported from a service they subscribe to (for example SpotGamma). CSV: instrument,name,price */
export function parseLevels(text: string): ExternalLevel[] {
  const out: ExternalLevel[] = [];
  text.replace(/^\uFEFF/, "").split(/\r\n|\r|\n/).filter(l => l.length).forEach((l, i) => {
    const f = l.split(",").map(x => x.replace(/^[\s"]+|[\s"]+$/g, "")); if (i === 0 && f[0].toLowerCase() === "instrument") return;
    const p = f[2] ? Number(f[2]) : NaN; if (f.length !== 3 || !f[0] || !(p > 0) || !Number.isFinite(p)) throw new Error(`السطر ${i + 1} غير صالح. الصيغة: instrument,name,price`);
    out.push({ instrument: f[0].toUpperCase(), name: f[1].slice(0, 40), price: p });
  });
  if (!out.length) throw new Error("الملف فارغ"); return out.slice(0, 200);
}
