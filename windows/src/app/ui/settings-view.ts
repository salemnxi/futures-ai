import { DEFAULT_SESSIONS } from "../../core/sessions";
import { Fmt, pad } from "../../core/time";
import { ALERTS, AlertKind, EngineConfig, STRATEGIES, StrategyID, Sym, alertAr, defaultConfig, strategyAr } from "../../core/types";
import { SECRETS, SecretID, SourceChoice, sourceAr } from "../../services/names";
import type { AppSettings, NewsChannel, NewsSource } from "../../services/settings";
import { Safe, h } from "./dom";
import { M, bridge, button, card, choice, iso, num, pct, title } from "./parts";

const KEYS: Record<SecretID, string> = { twelveData: "Twelve Data", goldAPI: "gold-api.com", databento: "Databento", financialJuice: "FinancialJuice", anthropic: "Claude API" };
export const S = { tab: 0, sym: "GC" as Sym, draft: undefined as unknown as AppSettings, base: "", importError: "", failed: undefined as SecretID | undefined };
const plain = (s: AppSettings) => JSON.stringify({ ...s, trayNotice: false });
const dirty = () => plain(S.draft) !== S.base;
/** Changes made elsewhere show up here, unless the person is in the middle of editing. */
export function syncDraft() { if (S.draft && dirty()) return; S.draft = structuredClone(M.state.settings); S.base = plain(S.draft); }
const valid = () => S.draft.sessions.every(x => x.startMin !== x.endMin) && Number.isInteger(S.draft.bridgePort) && S.draft.bridgePort >= 1024 && S.draft.bridgePort < 65536;

const note = (t: string) => h`<p class="s11">${t}</p>`;
const check = (act: string, v: string, label: string, on: boolean) => h`<label class="check"><input type="checkbox" data-change="${act}" data-v="${v}" ${on && h`checked`}><span>${label}</span></label>`;
const radio = (act: string, v: string, label: string, on: boolean) => h`<label class="check"><input type="radio" name="${act}" data-change="${act}" data-v="${v}" ${on && h`checked`}><span>${iso(label)}</span></label>`;
const stepper = (id: string, label: string | Safe, low: boolean, high: boolean) => h`<div class="stepper"><span class="tab">${label}</span><span class="steps"><button data-act="step" data-v="${id}:-1" aria-label="أقل" ${low && h`disabled`}>−</button><button data-act="step" data-v="${id}:1" aria-label="أكثر" ${high && h`disabled`}>+</button></span></div>`;
const pick = (c: SourceChoice[], t: string, n?: string) => h`<div class="pick"><b class="s12">${t}</b>${c.map(x => radio("source", x, sourceAr[x], S.draft.source === x))}${n && note(n)}</div>`;
const source = () => h`${card(h`${title("مصدر بيانات السوق")}
    ${pick(["free"], "مجاني", "أونصة الذهب الفورية من gold-api.com دون مفتاح، وصندوق QQQ بدل ناسداك من Twelve Data بمفتاح مجاني تنشئه أنت على twelvedata.com. أسعار مرجعية فقط، دون سيناريوهات أو سيولة أو مناطق دخول. مفتاح gold-api.com مجاني واختياري، ويضيف أعلى وأدنى سعر لليوم السابق.")}
    ${pick(["databento", "bridge"], "مدفوع", "سعر العقد نفسه مع الصفقات وعمق السوق، وبه تعمل السيناريوهات وعداد السيولة. يحتاج اشتراكك أنت، والتطبيق لا يشتري شيئاً.")}${pick(["none"], "بلا أسعار")}`, "list")}
  ${card(h`${title("المحاكاة")}${note("لتجربة شكل التطبيق فقط. أسعارها وهمية، وتتوقف عند إغلاق التطبيق، وتُحفظ في ملف منفصل.")}<div>${button("simulate", M.demo ? "إيقاف المحاكاة" : "تشغيل المحاكاة", "std", false, M.demo ? "off" : "on")}</div>`, "list")}
  ${card(h`${title("المفاتيح", "تُحفظ في «إدارة بيانات الاعتماد» في ويندوز فقط")}${SECRETS.map(id => { const saved = M.state.keys[id] === true; return h`<form class="key" data-submit="setKey" data-v="${id}"><label for="k-${id}" class="s12 w5">${iso(KEYS[id])}</label><input id="k-${id}" type="password" autocomplete="off" dir="ltr" maxlength="1000" placeholder="${saved ? "محفوظ" : "الصق المفتاح هنا"}"><button class="std">حفظ</button>${button("removeKey", "حذف", "std", !saved, id)}${S.failed === id && h`<span class="s11 down">تعذر الحفظ</span>`}</form>`; })}
    ${note("التطبيق يقرأ بيانات السوق فقط. لا توجد فيه أي وظيفة لإرسال أوامر تداول.")}`, "list")}
  ${card(h`${title("الجسر المحلي لإضافتي Bookmap وATAS")}<label class="row g8 s12">المنفذ على هذا الجهاز فقط <input class="port" dir="ltr" inputmode="numeric" maxlength="5" data-input="port" value="${S.draft.bridgePort}"></label>${note("تقرأ الإضافة رمز الاتصال من الملف bridge-token في مجلد بيانات التطبيق. لا يُفتح أي منفذ خارج الجهاز.")}<div>${button("dataFolder", "إظهار مجلد بيانات التطبيق", "std")}</div>`, "list")}`;

type NumKey = { [K in keyof EngineConfig]-?: EngineConfig[K] extends number ? K : never }[keyof EngineConfig];
/** key, lowest, highest, step, text */
const LIMITS: [NumKey, number, number, number, (v: number) => string][] = [
  ["minEvidenceGroups", 3, 5, 1, v => `مجموعات الأدلة المطلوبة: ${iso(v)}`], ["pressureConfirm", 0.5, 0.8, 0.01, v => `ضغط التأكيد: ${iso(`${pct(v)}%`)}`], ["minRewardRisk", 1, 4, 0.1, v => `أقل نسبة هدف إلى مخاطرة: ${iso(Fmt.number(v, 1))}`],
  ["staleAfterSec", 5, 60, 5, v => `إيقاف الإشارات بعد انقطاع: ${iso(Math.trunc(v))} ثانية`], ["newsBlockBeforeMin", 0, 60, 5, v => `المنع قبل الخبر المهم: ${iso(Math.trunc(v))} دقيقة`],
  ["commissionPerSide", 0, 20, 0.25, v => `العمولة لكل جهة: ${iso(`$${Fmt.number(v, 2)}`)}`], ["slippageTicks", 0, 10, 1, v => `الانزلاق: ${iso(v)} تك`],
];
function analysis(): Safe {
  const c = S.draft.configs[S.sym];
  return h`<div>${choice("cfgSym", [["GC", "GC"], ["NQ", "NQ"]], S.sym)}</div>${card(h`${title("النماذج المراقبة")}${STRATEGIES.map(s => check("strategy", s, strategyAr[s], c.enabled.includes(s)))}`, "list")}
    ${card(h`${title("الحدود", c.calibratedFrom ? `معايرة على ${c.calibratedFrom}` : "قيم بداية لم تُعاير بعد على بيانات تاريخية")}${LIMITS.map(([k, lo, hi, , t]) => stepper(k, t(c[k]), c[k] <= lo + 1e-9, c[k] >= hi - 1e-9))}<div>${button("defaults", "القيم الافتراضية", "std")}</div>`, "list")}`;
}
const clock = (m: number) => iso(`${pad(Math.floor(m / 60))}:${pad(m % 60)}`);
const sessions = () => card(h`${title("تعريف الجلسات", "بالوقت المحلي لكل مدينة")}${S.draft.sessions.map((s, i) => h`<div class="row g14"><span class="s13 w70">${s.nameAr}</span>${stepper(`start${i}`, clock(s.startMin), s.startMin <= 0, s.startMin >= 1425)}<span class="s13">إلى</span>${stepper(`end${i}`, clock(s.endMin), s.endMin <= 0, s.endMin >= 1425)}${num(s.tz, "s11")}</div>`)}
  ${note("يُضبط التوقيت الصيفي تلقائياً لكل مدينة، والعرض دائماً بتوقيت دبي. اليوم الكامل يتبع يوم البورصة من 17:00 إلى 16:00 بتوقيت شيكاغو.")}<div>${button("sessionDefaults", "القيم الافتراضية", "std")}</div>`, "list");
const alerts = () => card(h`${title("إشعارات ويندوز")}${ALERTS.map(k => check("alert", k, alertAr[k], S.draft.alerts.includes(k)))}${note("يُمنع تكرار التنبيه نفسه، وتوجد مهلة بين التنبيهات المتشابهة.")}${note("إذا لم تظهر الإشعارات، افتح إعدادات ويندوز، ثم النظام، ثم الإشعارات، وفعّل Futures AI.")}`, "list");
const news = () => h`${card(h`${title("الأخبار والتقويم")}${radio("newsSource", "official", "مجاني: مواعيد وبيانات رسمية من الجهات الأمريكية", S.draft.newsSource === "official")}${radio("newsSource", "financialJuice", "مدفوع: FinancialJuice، أخبار عاجلة وتقويم مع المتوقع والفعلي", S.draft.newsSource === "financialJuice")}
    ${S.draft.newsSource === "financialJuice" && h`<div class="row g8 s13">ما يشمله اشتراكك ${choice("newsChannel", [["calendar", "التقويم"], ["news", "الأخبار"], ["both", "كلاهما"]], S.draft.newsChannel)}</div>`}${note("المجاني يعرض بيانات الفيدرالي ومكتب التحليل الاقتصادي بعد نشرها بدقائق، ولا يشمل الأخبار العاجلة أو الجيوسياسية أو الأرقام المتوقعة.")}`, "list")}
  ${card(h`${title("Claude")}${check("claude", "", "شرح السيناريو النشط بجملة أو جملتين", S.draft.claudeEnabled)}${note("يُرسل ملخص قيم محسوبة إلى Anthropic، دون صفقات خام أو دفتر أوامر. طلب واحد لكل سيناريو نشط، ويُحسب على حسابك. يُرفض أي رد يحتوي رقماً غير موجود في الملخص. عند رفض النموذج الأساسي للطلب، قد تجيب Anthropic بنموذج بديل. تحتفظ Anthropic بالطلبات 30 يوماً لهذا النموذج.")}`, "list")}`;
const levels = () => card(h`${title("مستويات صدّرتها من اشتراكك", "مثل SpotGamma")}${note("ملف CSV بثلاثة أعمدة: instrument,name,price. تُعرض في صفحة التفاصيل كما هي ولا تدخل في السيناريوهات.")}<div class="row g10">${button("importLevels", "اختيار ملف…", "std")}${button("clearLevels", "مسح", "std", !S.draft.levels.length)}<span class="s12">${iso(S.draft.levels.length)} مستوى</span></div>${S.importError && h`<div class="s12 down">${S.importError}</div>`}`, "list");

export const settingsView = () => h`<div class="page"><div>${choice("settingsTab", [[0, "المصدر والمفاتيح"], [1, "التحليل"], [2, "الجلسات"], [3, "التنبيهات"], [4, "الأخبار وClaude"], [5, "استيراد مستويات"]], S.tab)}</div>
  <div class="scroll col" data-key="${S.tab}">${[source, analysis, sessions, alerts, news, levels][S.tab]()}</div>
  <div class="row g10"><span class="s11">إعادة التطبيق تعيد الاتصال بالمصدر.</span><i class="gap"></i>${button("revert", "تراجع", "std", !dirty())}${button("save", "حفظ وتطبيق", "std primary", !dirty() || !valid())}</div></div>`;

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
function step(id: string, by: number) {
  const m = /^(start|end)(\d+)$/.exec(id); if (m) { const s = S.draft.sessions[+m[2]], k = m[1] === "start" ? "startMin" : "endMin"; s[k] = clamp(s[k] + by * 15, 0, 1425); return; }
  // Rounded to the hundredth, so many small steps do not add up to 0.5700000001.
  const l = LIMITS.find(x => x[0] === id), c = S.draft.configs[S.sym]; if (l) c[l[0]] = clamp(Math.round((c[l[0]] + by * l[3]) * 100) / 100, l[1], l[2]);
}
export async function setKey(id: SecretID, input: HTMLInputElement) { const value = input.value; if (!value.trim()) return; input.value = ""; S.failed = await bridge.ask("setKey", { id, value }) ? undefined : id; }
/** Actions of the settings window. Returns false when the action is not one of them. */
export async function settingsAct(act: string, v: string): Promise<boolean> {
  const d = S.draft;
  switch (act) {
    case "settingsTab": S.tab = Number(v); break; case "cfgSym": S.sym = v as Sym; break; case "newsChannel": d.newsChannel = v as NewsChannel; break;
    case "step": { const [id, by] = v.split(":"); step(id, Number(by)); break; }
    case "defaults": d.configs[S.sym] = defaultConfig(S.sym); break; case "sessionDefaults": d.sessions = DEFAULT_SESSIONS.map(s => ({ ...s })); break;
    case "revert": S.base = plain(d); syncDraft(); break; case "save": if (dirty() && valid()) { S.base = plain(d); bridge.send("apply", d); } break;
    case "removeKey": await bridge.ask("removeKey", v as SecretID); break; case "dataFolder": bridge.send("dataFolder", null); break; case "clearLevels": d.levels = []; break;
    case "importLevels": { const r = await bridge.ask("levels", null); if (r) { S.importError = r.error ?? ""; if (r.levels) d.levels = r.levels; } break; }
    default: return false;
  }
  return true;
}
const toggle = <T>(all: T[], a: T[], v: T, on: boolean) => all.filter(x => x === v ? on : a.includes(x));
export function settingsChange(act: string, v: string, on: boolean) {
  const d = S.draft, c = d.configs[S.sym];
  if (act === "source") d.source = v as SourceChoice; else if (act === "newsSource") d.newsSource = v as NewsSource; else if (act === "claude") d.claudeEnabled = on;
  else if (act === "strategy") c.enabled = toggle(STRATEGIES, c.enabled, v as StrategyID, on); else if (act === "alert") d.alerts = toggle(ALERTS, d.alerts, v as AlertKind, on);
}
export const settingsInput = (act: string, v: string) => { if (act === "port") S.draft.bridgePort = /^\d+$/.test(v) ? Number(v) : 0; };
