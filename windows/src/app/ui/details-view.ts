import { BacktestReport, MIN_SAMPLE, Stats, displayable } from "../../core/stats";
import { Fmt } from "../../core/time";
import { FlowMark, MarketSnapshot, StrategyID, dirAr, feedAr, kindAr, statusAr, strategyAr, text } from "../../core/types";
import type { LogPage } from "../ipc";
import { Safe, h } from "./dom";
import { sessionsCard } from "./main-view";
import { M, button, card, choice, demoStrip, iso, num, pct, signed, symbols, title } from "./parts";

export type DetailTab = "flow" | "sessions" | "evidence" | "related" | "source" | "tests" | "log";
export const TABS: [DetailTab, string][] = [["flow", "التدفق"], ["sessions", "الجلسات"], ["evidence", "الأدلة"], ["related", "الأسواق والأخبار"], ["source", "مصدر القيم"], ["tests", "الاختبارات"], ["log", "السجل"]];
export const D = { tab: "flow" as DetailTab, log: { rows: [], scenarios: [] } as LogPage, reports: [] as BacktestReport[] };

const kv = (k: string, v: string) => h`<div class="cell"><span class="s11">${iso(k)}</span>${num(v, "s15 w5")}</div>`;
const none = (t: string) => h`<div class="s12 sub">${t}</div>`;
function flow(s: MarketSnapshot): Safe {
  const p = (v?: number) => v === undefined ? "—" : text(s.symbol, v), f = s.flow, c = s.context, v = s.profile;
  const marks = (t: string, a: FlowMark[], dir = true) => card(h`${title(t)}${!a.length && none("لا شيء مرصود")}${a.slice(-6).reverse().map(x => h`<div class="row g14">${dir && num(Fmt.time(x.ts), "s11")}${num(text(s.symbol, x.price), "s13 w5 w96")}${x.size > 0 && num(x.size, "s13 w5 w56")}${dir && h`<span class="s12 ${x.direction === "long" ? "up" : "down"}">${dirAr(x.direction)}</span>`}<span class="s12 sub">${x.note}</span><i class="gap"></i><span class="s11">${x.estimated ? "تقدير" : "مرصود"}</span></div>`)}`, "list");
  return h`${card(h`${title("توزيع حجم اليوم")}<div class="cells">${kv("VWAP", p(v?.vwap))}${kv("POC", p(v?.poc))}${kv("VAH", p(v?.vah))}${kv("VAL", p(v?.val))}${kv("الحجم", v ? Fmt.number(v.volume, 0) : "—")}</div><i class="hr"></i>
    <div class="cells">${kv("دلتا آخر دقيقة", signed(f.delta1m, 0))}${kv("الدلتا التراكمية", signed(f.cvd, 0))}${kv("ATR 1 د", p(c.atr1))}${kv("ATR 5 د", p(c.atr5))}${kv("ATR 15 د", p(c.atr15))}</div>${s.bookCoverage && h`<p class="s11">نطاق العمق المستلم: ${iso(s.bookCoverage)}</p>`}`)}
    ${marks("سيولة منفّذة: أعلى تركّز اليوم", f.topExecuted, false)}${marks("امتصاص", f.absorptions)}${marks("أوامر مخفية (Iceberg)", f.icebergs)}${marks("سحب سيولة", f.sweeps)}${marks("تباعد الدلتا", f.divergences)}`;
}
function evidence(s: MarketSnapshot): Safe {
  const c = s.scenario, x = s.context, t = (v: number) => v > 0 ? "صاعد" : v < 0 ? "هابط" : "غير محدد";
  return h`${card(h`${title("أدلة السيناريو الحالي")}${c ? h`<div class="s13">${iso(`${strategyAr[c.strategy]}، ${dirAr(c.direction)}، ${statusAr[c.status]}`)}</div>${c.evidence.map(e => h`<div class="row g8"><span class="mark ${e.met ? "up" : "sub"}" aria-label="${e.met ? "متحقق" : "غير متحقق"}">${e.met ? "✓" : "–"}</span><span class="s13">${e.name}</span><i class="gap"></i>${e.required && h`<span class="s11">شرط أساسي</span>`}</div>`)}` : none("لا يوجد سيناريو الآن")}`, "list")}
    ${card(h`${title("المخاطر والسياق")}<div class="s13">اتجاه 5 د: ${t(x.trend5)}، 15 د: ${t(x.trend15)}، ساعة: ${t(x.trend60)}</div>${x.riskNotes.map(r => h`<div class="s13">${r}</div>`)}`, "list")}`;
}
function related(s: MarketSnapshot): Safe {
  const all = [...M.headlines, ...M.upcoming], lv = M.state.settings.levels;
  return h`${card(h`${title("الأسواق المرتبطة", "ارتباط متحرك لعوائد الدقيقة، ولا يُفترض ثباته")}${!s.context.intermarket.length && none("غير متاح من المصدر الحالي")}${s.context.intermarket.map(r => h`<div class="row g8">${num(r.id, "s13 w5")}${num(signed(r.changePct, 2) + "%", "s13")}<i class="gap"></i>${r.correlation === undefined ? h`<span class="s12 sub">عينة ${iso(r.samples)} من 60</span>` : h`<span class="s12">ارتباط ${signed(r.correlation, 2)}${Math.abs(r.correlation) >= 0.5 && "، مؤثر الآن"}</span>`}</div>`)}`, "list")}
    ${card(h`${title("التقويم والأخبار")}${!all.length && none(`المصدر: ${feedAr[M.out?.newsState.s ?? "idle"]}`)}${all.map(x => h`<div class="row g8 base">${num(Fmt.dateTime(x.time), "s11")}<span class="s12 ${x.impact === 1 && "w6"}">${iso(x.title)}</span><i class="gap"></i>${(x.actual ?? x.forecast ?? x.previous) !== undefined && num(`${x.actual ?? "—"} / ${x.forecast ?? "—"} / ${x.previous ?? "—"}`, "s11", "الفعلي / المتوقع / السابق")}${num(x.source, "s11")}</div>`)}`, "list")}
    ${lv.length > 0 && card(h`${title("مستويات مستوردة منك", "للعرض فقط، لا تدخل في السيناريوهات")}${lv.map(l => h`<div class="row g8">${num(l.instrument, "s12 w5")}<span class="s12">${l.name}</span><i class="gap"></i>${num(Fmt.number(l.price, 2), "s13")}</div>`)}`, "list")}`;
}
function source(s: MarketSnapshot): Safe {
  const i = s.source, q = s.quality;
  return h`${card(h`${title("المصدر")}<div class="cells">${kv("المزوّد", i?.provider ?? "—")}${kv("العقد", i?.contract ?? "—")}${kv("النوع", i ? kindAr[i.kind] : "—")}${kv("آخر حدث (دبي)", q.lastEvent > 0 ? Fmt.time(q.lastEvent) : "—")}${kv("وصل (دبي)", q.lastRecv > 0 ? Fmt.time(q.lastRecv) : "—")}</div>`)}
    ${card(h`${title("كل قيمة ومصدرها")}<div class="table prov">${s.provenance.map(p => h`<span class="s12 w5">${p.id}</span>${num(p.value, "s12")}<span class="s11"><span class="ink">${p.method}</span><br>${p.source}</span>${num(Fmt.time(p.eventTime), "s11")}`)}</div>`)}`;
}
const NAMES: Record<string, string> = { all: "الإجمالي", asia: "آسيا", london: "لندن", newyork: "نيويورك", other: "خارج الجلسات", trend: "اتجاه", range: "نطاق عرضي", news: "قرب خبر", quiet: "دون أخبار" };
const stats = (x: Stats) => h`<span class="s12 ink">${strategyAr[x.id as StrategyID] ?? NAMES[x.id] ?? x.id}</span>${num(x.n, "s13")}${x.sufficient ? h`${num(`${pct(x.hitRate ?? 0)}%`, "s13")}${num(`${pct(x.hitLow ?? 0)}–${pct(x.hitHigh ?? 0)}%`, "s13")}${num(signed(x.meanR ?? 0, 2), "s13")}${num(signed(x.meanUSD ?? 0, 0), "s13")}${num(Fmt.number(x.medianMinutes ?? 0, 0), "s13")}` : h`<span class="s11 five">عينة غير كافية</span>`}`;
/** Results appear only for real market history with a large enough unseen sample; anything else says why not. */
const report = (r: BacktestReport) => card(h`${title(`${r.symbol}، ${kindAr[r.kind]}`, `${r.firstDate} – ${r.lastDate}`)}${displayable(r)
  ? h`<div class="table t7 s11">${["", "صفقات", "الهدف قبل الإلغاء", "مجال 95%", "متوسط R", "متوسط $", "المدة د"].map(x => h`<span>${x}</span>`)}${[r.overall, ...r.byStrategy, ...r.bySession, ...r.byRegime, ...r.byNews].map(stats)}</div><div>${button("useReport", `استخدام إعدادات هذه المعايرة مع ${r.symbol}`, "std", !r.calibrated, r.id)}</div>`
  : h`<div class="s12">حُجبت نتائج الأداء: ${r.kind === "historical" ? `العينة ${r.trades} صفقة وغير كافية` : "البيانات محاكاة"}</div>`}${r.notes.map(n => h`<div class="s11">${n}</div>`)}`, "list");
const tests = () => h`${card(h`${title("قاعدة العرض")}<p class="s12 sub">تظهر نتائج الأداء فقط من بيانات سوق تاريخية، وبعد ${MIN_SAMPLE} صفقة على الأقل في فترة اختبار لم تُستخدم في المعايرة. تُشغّل الاختبارات بالأداة futures-cli كما في الدليل.</p>`)}${D.reports.length ? D.reports.map(report) : card(h`<div class="s13 sub">لا توجد نتائج محفوظة</div>`)}`;
const log = () => h`${card(h`<div class="row">${title("سجل التشغيل والأخطاء", "المفاتيح لا تُكتب هنا")}<i class="gap"></i>${button("refresh", "تحديث", "std")}</div>${D.log.rows.map(r => h`<div class="row g10 base">${num(Fmt.dateTime(r.ts), "s11")}<span class="s12 ${r.level !== "info" && "down"}">${r.message}</span></div>`)}`, "list")}
  ${card(h`${title("آخر السيناريوهات")}${!D.log.scenarios.length && none("لا توجد سيناريوهات مسجلة بعد")}${D.log.scenarios.map(s => h`<div class="row g10 base">${num(Fmt.dateTime(s.updatedAt), "s11")}<span class="s12">${iso(`${s.symbol}، ${strategyAr[s.strategy]}، ${dirAr(s.direction)}، ${statusAr[s.status]}`)}</span><span class="s11">${s.statusNote}</span></div>`)}`, "list")}`;

export function detailsView(): Safe {
  const s = M.market, t = D.tab;
  return h`<div class="page"><div class="row between">${choice("tab", TABS, t)}${symbols()}</div>${M.demo ? demoStrip() : M.noSource && card(h`<div class="s13 sub">لا يوجد مصدر بيانات متصل، لذلك لا توجد قيم للعرض.</div>`)}
    <div class="scroll col" data-key="${t}">${t === "tests" ? tests() : t === "log" ? log() : s && (t === "flow" ? flow(s) : t === "sessions" ? sessionsCard(s, [...s.sessions, ...s.extendedSessions]) : t === "evidence" ? evidence(s) : t === "related" ? related(s) : source(s))}</div></div>${M.demo && h`<div class="frame"></div>`}`;
}
