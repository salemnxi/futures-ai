import { DAY, HOUR, SEC, civil, local, nowUs, pad, parseIso } from "../core/time";
import { FeedState, NewsItem } from "../core/types";
import { Json, http, object } from "./http";

/** Free news and calendar from US government publishers. No key, no forecasts and no actual figures.
 *  Calendar: OMB "Schedule of Release Dates for Principal Federal Economic Indicators for 2027" and the Fed's 2027 FOMC dates (built in, read 2026-12-27),
 *            refreshed from the Federal Reserve calendar and BEA release dates.
 *  Headlines: Federal Reserve and BEA RSS feeds. BLS refuses automated requests, so its dates come only from the OMB schedule. */
const NY = "America/New_York";
export const at = (y: number, m: number, d: number, h: number, min: number) => local(NY, y, m, d, h * 60 + min);
/** [id, title, impact, hour, minute, day of the month for January to December 2027 (0 = none), source] */
const RELEASES: [string, string, number, number, number, number[], string][] = [
  ["nfp", "الوظائف الأمريكية NFP والبطالة", 1, 8, 30, [8, 5, 5, 2, 7, 4, 2, 6, 3, 8, 5, 3], "BLS"],
  ["cpi", "التضخم الأمريكي CPI", 1, 8, 30, [13, 11, 10, 13, 12, 10, 14, 11, 14, 14, 10, 10], "BLS"],
  ["ppi", "أسعار المنتجين PPI", 1, 8, 30, [14, 12, 12, 14, 13, 11, 15, 10, 10, 15, 12, 15], "BLS"],
  ["retail", "مبيعات التجزئة", 1, 8, 30, [15, 17, 16, 16, 14, 16, 16, 16, 16, 15, 16, 15], "Census"],
  ["pce", "الدخل والإنفاق وتضخم PCE", 1, 8, 30, [28, 25, 31, 29, 27, 25, 29, 25, 30, 28, 24, 22], "BEA"],
  ["gdp", "الناتج المحلي الإجمالي GDP", 1, 8, 30, [28, 25, 31, 29, 27, 25, 29, 25, 30, 28, 24, 22], "BEA"],
  ["durable", "طلبيات السلع المعمرة", 2, 8, 30, [27, 25, 25, 27, 27, 25, 28, 25, 27, 27, 24, 22], "Census"],
  ["eci", "تكلفة التوظيف ECI", 2, 8, 30, [29, 0, 0, 30, 0, 0, 30, 0, 0, 29, 0, 0], "BLS"],
  ["indpro", "الإنتاج الصناعي", 2, 9, 15, [15, 17, 15, 15, 17, 16, 16, 17, 16, 18, 17, 16], "Federal Reserve"],
];
/** Second day of each 2027 meeting. The Fed calls each date tentative until the meeting before it. */
const FOMC = [[1, 27], [3, 17], [4, 28], [6, 9], [7, 28], [9, 15], [10, 27], [11, 17]];
const FED = "Federal Reserve", tradeDay = (t: number) => { const c = civil(NY, t); return `${pad(c.y, 4)}-${pad(c.m)}-${pad(c.d)}`; };
const item = (id: string, title: string, time: number, impact: number, source: string): NewsItem => ({ id: `${id}-${tradeDay(time)}`, title, country: "US", time, impact, source, isCalendar: true });
export const builtIn = (): NewsItem[] => [
  ...RELEASES.flatMap(([id, t, imp, h, m, days, src]) => days.flatMap((d, i) => d ? [item(id, t, at(2027, i + 1, d, h, m), imp, src)] : [])),
  ...FOMC.flatMap(([m, d]) => [item("fomc", "قرار الفائدة من الفيدرالي", at(2027, m, d, 14, 0), 1, FED), item("presser", "المؤتمر الصحفي للفيدرالي", at(2027, m, d, 14, 30), 1, FED)]),
];
/** "2:00 p.m." in New York time. */
export function clock(s: string): [number, number] | undefined {
  const l = s.toLowerCase(), p = /^(\d+)(?::(\d+))?/.exec(l), pm = l.includes("p.m"); if (!p || +p[1] < 1 || +p[1] > 12 || !(pm || l.includes("a.m"))) return undefined; return [+p[1] % 12 + (pm ? 12 : 0), +(p[2] ?? 0)];
}
/** federalreserve.gov/json/calendar.json: rate decisions, minutes, Beige Book, speeches and testimony. */
export function fed(o: Json | undefined): NewsItem[] {
  return (Array.isArray(o?.events) ? o.events : []).flatMap((e: any): NewsItem[] => {
    const ym = /^(\d{4})-(\d+)$/.exec(String(e?.month ?? "")), day = Number(String(e?.days ?? "").trim() || NaN), c = clock(String(e?.time ?? "")), title = e?.title;
    if (!ym || +ym[1] < 2026 || typeof title !== "string" || !Number.isInteger(day) || day < 1 || day > 31 || !c) return [];
    const t = at(+ym[1], +ym[2], day, c[0], c[1]), low = title.toLowerCase();
    if (e.type === "FOMC") return low.includes("minutes") ? [item("minutes", "محضر اجتماع الفيدرالي", t, 1, FED)] : low.includes("press") ? [item("presser", "المؤتمر الصحفي للفيدرالي", t, 1, FED)] : low.includes("meeting") ? [item("fomc", "قرار الفائدة من الفيدرالي", t, 1, FED)] : [];
    if (e.type === "Beige") return [item("beige", "تقرير Beige Book", t, 2, FED)];
    if (e.type !== "Speeches" && e.type !== "Testimony") return [];
    const who = title.split(" - ").at(-1)!, x = item("talk", `${e.type === "Testimony" ? "شهادة" : "كلمة"}: ${who}`, t, who.includes("Chair") && !who.includes("Vice Chair") ? 1 : 2, FED); x.id += `-${c[0]}${c[1]}-${who}`; return [x];
  });
}
/** BEA release dates replace the built-in GDP and PCE days when they can be read. */
export const bea = (o: Json | undefined): NewsItem[] => [["Gross Domestic Product", "gdp", "الناتج المحلي الإجمالي GDP"], ["Personal Income and Outlays", "pce", "الدخل والإنفاق وتضخم PCE"]].flatMap(([k, id, t]) =>
  (Array.isArray(o?.[k]?.release_dates) ? o[k].release_dates : []).flatMap((s: unknown) => { const d = parseIso(String(s)); return d === undefined ? [] : [item(id, t, d, 1, "BEA")]; }));
export const byTime = (a: NewsItem, b: NewsItem) => a.time - b.time || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
export function merge(f: NewsItem[], b: NewsItem[]): NewsItem[] { const m = new Map<string, NewsItem>(); for (const x of [...builtIn().filter(x => !b.length || x.source !== "BEA"), ...b, ...f]) m.set(x.id, x); return [...m.values()].sort(byTime); }

const ENT: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'" };
const plain = (s: string) => s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>|&(#x[\da-f]+|#\d+|\w+);/gi, (m, c, e) => c ?? (e[0] === "#" ? String.fromCodePoint(Math.min(0x10ffff, e[1].toLowerCase() === "x" ? parseInt(e.slice(2), 16) : +e.slice(1))) : ENT[e] ?? m)).trim();
/** Minimal RSS reader: title, link, date. */
export const rss = (x: string) => [...x.matchAll(/<item\b[^>]*>([\s\S]*?)<\/item>/g)].flatMap(([, b]) => {
  const g = (t: string) => plain(new RegExp(`<${t}\\b[^>]*>([\\s\\S]*?)</${t}>`).exec(b)?.[1] ?? ""), title = g("title"), d = parseIso(g("pubDate")); return title && d !== undefined ? [{ title: title.slice(0, 200), link: g("link"), time: d }] : [];
});
export const headlines = (x: string, source: string, host: string, monetary: boolean, keep: (t: string) => boolean = () => true): NewsItem[] => rss(x).filter(r => keep(r.title)).map(r => {
  const u = URL.parse(r.link); return { id: `rss-${r.link}`, title: r.title, country: "US", time: r.time, impact: monetary ? 1 : 2, source, isCalendar: false, ...(u?.protocol === "https:" && u.host === host ? { url: r.link } : {}) };
});
export const beaKeep = (t: string) => ["GDP", "Gross Domestic Product", "Personal Income and Outlays", "International Trade in Goods"].some(k => t.startsWith(k) || t.includes(`(${k})`)) && !t.includes("by State") && !t.includes("by County");

export interface NewsService { onItems?: (i: NewsItem[]) => void; onBreaking?: (i: NewsItem) => void; onState?: (s: FeedState) => void; start(): void; stop(): void }
export class OfficialNews implements NewsService {
  onItems?: (i: NewsItem[]) => void; onBreaking?: (i: NewsItem) => void; onState?: (s: FeedState) => void;
  private timer?: NodeJS.Timeout; private polls = 0; private fedItems: NewsItem[] = []; private beaItems: NewsItem[] = []; private news: Record<string, NewsItem[]> = {}; private seen?: Set<string>;
  start() { this.publish(); this.timer = setInterval(() => void this.poll(), 300_000); void this.poll(); }
  stop() { clearInterval(this.timer); this.timer = undefined; }
  /** Headlines every five minutes, calendars every six hours. */
  private async poll() {
    const full = this.polls++ % 72 === 0 || !this.fedItems.length || !this.beaItems.length, H = "https://www.federalreserve.gov"; let ok = 0;
    const get = async (u: string, use: (t: string) => void) => { try { const r = await http(u, { headers: { "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) CalendarClient/1.0" }, signal: AbortSignal.timeout(20_000) }); if (r.status === 200) { use(await r.text()); ok++; } } catch { /* counted by ok */ } };
    await Promise.all([
      ...(full ? [get(`${H}/json/calendar.json`, t => { const x = fed(object(t)); if (x.length) this.fedItems = x; }), get("https://apps.bea.gov/API/signup/release_dates.json", t => { const x = bea(object(t)); if (x.length) this.beaItems = x; })] : []),
      get(`${H}/feeds/press_monetary.xml`, t => { this.news.m = headlines(t, FED, "www.federalreserve.gov", true); }), get(`${H}/feeds/speeches.xml`, t => { this.news.s = headlines(t, FED, "www.federalreserve.gov", false); }),
      get("https://apps.bea.gov/rss/rss.xml", t => { this.news.b = headlines(t, "BEA", "www.bea.gov", false, beaKeep); }),
    ]);
    if (!this.timer) return;
    this.onState?.(ok > 0 ? { s: "connected" } : { s: "reconnecting", detail: "تعذر الوصول إلى المواقع الرسمية، والتقويم من النسخة المحفوظة" });
    if (this.seen) for (const n of this.news.m ?? []) if (!this.seen.has(n.id) && nowUs() - n.time < HOUR) this.onBreaking?.(n);
    if (ok > 0) { this.seen ??= new Set(); for (const n of Object.values(this.news).flat()) this.seen.add(n.id); }
    this.publish();
  }
  private publish() {
    const n = nowUs(), cal = merge(this.fedItems, this.beaItems).filter(x => x.time > n - DAY && x.time < n + 60 * DAY), head = Object.values(this.news).flat().filter(x => x.time > n - 30 * DAY && x.time <= n + 3600 * SEC).sort((a, b) => b.time - a.time).slice(0, 15);
    this.onItems?.([...cal, ...head].sort(byTime));
  }
}
