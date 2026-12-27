/** Times are whole microseconds since 1970 UTC: exact in a JavaScript number, unlike nanoseconds. */
export const SEC = 1e6, MIN = 60 * SEC, HOUR = 3600 * SEC, DAY = 86400 * SEC;
export const nowUs = () => Date.now() * 1000;
export const parseIso = (s: string): number | undefined => { const t = Date.parse(s); return Number.isNaN(t) ? undefined : Math.floor(t / 1000) * SEC; };
export const pad = (n: number, w = 2) => String(n).padStart(w, "0");

// Clock changes come from the system time zone database. Offsets only change on quarter hours, so they are cached per quarter.
const fmts = new Map<string, Intl.DateTimeFormat>(), offs = new Map<string, Map<number, number>>();
export function validZone(tz: string): boolean { try { new Intl.DateTimeFormat("en-US", { timeZone: tz }); return true; } catch { return false; } }
/** Seconds east of UTC in `tz` at UTC second `s`. */
export function offset(tz: string, s: number): number {
  let m = offs.get(tz); if (!m) offs.set(tz, m = new Map());
  const q = Math.floor(s / 900), hit = m.get(q); if (hit !== undefined) return hit;
  let f = fmts.get(tz);
  if (!f) fmts.set(tz, f = new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric" }));
  const p: Record<string, number> = {}; for (const x of f.formatToParts(q * 900_000)) p[x.type] = Number(x.value);
  const o = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) / 1000 - q * 900;
  if (m.size > 20_000) m.clear();
  m.set(q, o); return o;
}
export interface Civil { y: number; m: number; d: number; h: number; min: number; s: number; /** 0 = Sunday */ wd: number }
export function civil(tz: string, us: number): Civil {
  const s = Math.floor(us / SEC), d = new Date((s + offset(tz, s)) * 1000);
  return { y: d.getUTCFullYear(), m: d.getUTCMonth() + 1, d: d.getUTCDate(), h: d.getUTCHours(), min: d.getUTCMinutes(), s: d.getUTCSeconds(), wd: d.getUTCDay() };
}
/** Local wall time to UTC. Day and minute may overflow; the calendar is normalised. */
export function local(tz: string, y: number, m: number, d: number, minutes: number): number {
  const w = Date.UTC(y, m - 1, d, 0, minutes) / 1000; let t = w - offset(tz, w); t = w - offset(tz, t); return t * SEC;
}
const DUBAI = 4 * 3600;
const DAYS = ["الأحد", "الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت"];
const MONTHS = ["يناير", "فبراير", "مارس", "أبريل", "مايو", "يونيو", "يوليو", "أغسطس", "سبتمبر", "أكتوبر", "نوفمبر", "ديسمبر"];
const nf = new Map<number, Intl.NumberFormat>();
const dub = (us: number) => new Date((Math.floor(us / SEC) + DUBAI) * 1000);
/** All display times are Dubai time. */
export const Fmt = {
  number(v: number, decimals: number): string {
    if (!Number.isFinite(v)) return "—";
    let f = nf.get(decimals);
    if (!f) nf.set(decimals, f = new Intl.NumberFormat("en-US", { minimumFractionDigits: decimals, maximumFractionDigits: decimals, roundingMode: "halfEven" } as Intl.NumberFormatOptions));
    return f.format(v);
  },
  time(us: number) { const d = dub(us); return `${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}:${pad(d.getUTCSeconds())}`; },
  shortTime(us: number) { return Fmt.time(us).slice(0, 5); },
  dateTime(us: number) { const d = dub(us); return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())} ${Fmt.time(us)}`; },
  arabicDay(us: number) { const d = dub(us); return `${DAYS[d.getUTCDay()]} ${d.getUTCDate()} ${MONTHS[d.getUTCMonth()]}`; },
};
/** Half away from zero, like the Mac version. */
export const rnd = (x: number) => x < 0 ? -Math.round(-x) : Math.round(x);
