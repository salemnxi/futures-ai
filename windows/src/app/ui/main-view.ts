import { CME, FRAMES, isTrading, remaining, stateAr, timerText } from "../../core/sessions";
import { Fmt, SEC, nowUs } from "../../core/time";
import { BookPressure, BreakState, Direction, EntryZone, LiquidityLevel, MarketSnapshot, SessionRange, breakAr, buyShare, dirAr, liqAr, statusAr, strategyAr, text, windowComplete, zoneAr, zoneReason } from "../../core/types";
import { Safe, h } from "./dom";
import { M, button, card, change, choice, demoStrip, feedText, iso, nameAr, num, opensAt, pct, signed, symbols, title, until, when } from "./parts";

function status(): [string, string] {
  if (M.noSource) return [M.closed ? stateAr(M.closed) : "لا يوجد مصدر", "sub"]; if (M.free) return M.out?.free[M.sym] ? ["سعر مرجعي، دون إشارات", "sub"] : ["لا يوجد سعر", "down"];
  const f = M.feed; if (M.demo) return f.s === "connected" ? ["محاكاة تعمل", "sub"] : [feedText(f), "sub"];
  if (f.s === "connected") {
    const c = CME.state(nowUs()), q = M.market?.quality; if (!isTrading(c)) return [stateAr(c), "sub"]; if (!q?.ok) return ["متصل، البيانات غير مكتملة", "down"];
    return [`متصل${q.latencyMs === undefined ? "" : `، التأخر ${iso(`${Math.trunc(Math.max(0, q.latencyMs))} ms`)}`}`, "up"];
  }
  return [feedText(f), f.s === "failed" || f.s === "reconnecting" ? "down" : "sub"];
}
function topBar(): Safe {
  const [t, c] = status();
  return h`<header class="top"><h1>Futures AI</h1>${symbols("big")}<div class="right"><span class="state" title="${M.feed.detail}"><i class="dot bg-${c}"></i>${t}</span>${button("open", "التفاصيل", "link", false, "details")}${button("open", "الإعدادات", "link", false, "settings")}</div></header>`;
}
let turn = 0; setInterval(() => { turn++; }, 8000);
/** One quiet line: the next important release, then the latest headlines, one at a time. */
function newsStrip(): Safe {
  const head = M.headlines, x = head[turn % Math.max(1, head.length)], e = M.upcoming.find(n => n.impact === 1);
  return h`<div class="news">${e && h`<b>${iso(e.title)}</b><span class="tab ${e.time - nowUs() < 3600 * SEC ? "down" : "sub"}">${until(e.time)}</span><i class="bar"></i>`}${x
    ? h`<button class="headline" data-key="${x.id}" data-act="link" data-v="${x.url}" title="${x.title}"><span class="s11">${iso(`${x.source}، ${when(x.time)}`)}</span><span class="cut">${iso(x.title)}</span></button>`
    : h`<span class="sub">${M.out?.newsState.detail ?? "لا توجد عناوين حديثة"}</span>`}</div>`;
}
const noSourceCard = () => card(h`<div class="huge">${!M.closed ? "السوق مفتوح" : M.closed.s === "weekend" || M.closed.s === "dailyBreak" ? "السوق مغلق" : stateAr(M.closed)}</div>${M.closed && h`<div class="s15">${opensAt()}</div>`}<i class="short"></i>
  <div class="s17">لا يوجد مصدر بيانات متصل</div><div class="s13 sub">لا يعرض التطبيق أي سعر حتى تربط مصدراً مرخصاً، مثل Databento أو Bookmap أو ATAS.</div><div class="row g16">${button("open", "ربط مصدر", "dark", false, "settings")}${button("simulate", "تجربة بأسعار وهمية", "link sub", false, "on")}</div>`, "center");
const closedStrip = (hasPrice: boolean) => h`<div class="strip closed"><b>${stateAr(M.closed!)}</b><span>${opensAt()}</span>${hasPrice && h`<span class="sub">السعر المعروض هو آخر سعر قبل الإغلاق.</span>`}</div>`;
const stopStrip = (s: MarketSnapshot) => h`<div class="strip stop"><b class="down">الإشارات متوقفة</b><span>${[...s.quality.reasons, M.feed.detail].filter(Boolean).join("، ")}</span></div>`;

function priceCard(s: MarketSnapshot): Safe {
  const w = s.pressure.find(x => x.minutes === M.state.pressureWindow), b = w && buyShare(w), up = b === undefined ? undefined : pct(b), c = s.changePct;
  return card(h`<div class="head"><div><div class="s12 sub">${iso(`${nameAr(s.symbol)}، ${M.demo ? "سعر وهمي" : s.source?.contract ?? s.symbol}`)}</div>${num(s.price === undefined ? "—" : text(s.symbol, s.price), `price ${s.quality.ok ? "" : "sub"}`, M.source("السعر الحالي"))}</div>
    <div class="end">${c === undefined ? num("—", "s18 sub") : num(change(c), `s18 ${c >= 0 ? "up" : "down"}`)}<div class="s11">${s.changeBasis ? `مقارنة مع ${s.changeBasis}` : "لا يوجد سعر مرجعي بعد"}</div><div class="s12 w5">${s.context.marketState}</div></div></div>
    <div class="press" title="${M.source(`ضغط ${M.state.pressureWindow} د`)}">${up === undefined ? h`<div class="row"><span class="s12 sub">لا توجد صفقات كافية لحساب الضغط</span></div>`
      : h`<div class="row between"><span class="s12">شراء ${num(`${up}%`, "s14 w6 up")}</span><span class="row g6">${choice("pressureWindow", [[1, "1"], [5, "5"], [15, "15"], [30, "30"]], M.state.pressureWindow, "small")}<span class="s11">دقيقة</span></span><span class="s12">${num(`${100 - up}%`, "s14 w6 down")} بيع</span></div>`}
    <div class="split">${up === undefined ? h`<i class="bg-line" style="flex:1"></i>` : h`<i class="bg-up" style="flex:${up}"></i><i class="bg-down" style="flex:${100 - up}"></i>`}</div>
    <div class="row between s11"><span>نسبة الأحجام المنفذة بأوامر مهاجمة، وليست احتمال نجاح.</span>${w && up !== undefined && !windowComplete(w) && h`<span>النافذة غير مكتملة</span>`}</div></div>`);
}
const cell = (t: string, v: string, note?: string, cls = "s15 w5") => h`<div class="cell"><span class="s11">${t}</span>${num(v, cls)}${note && h`<span class="s10 cut">${iso(note)}</span>`}</div>`;
function scenarioCard(s: MarketSnapshot): Safe {
  const c = s.scenario!, p = (v: number) => text(s.symbol, v), e = M.out?.explanations[c.id], side = c.direction === "long" ? s.buyLiquidity : s.sellLiquidity;
  // Largest resting level on the side that supports the scenario.
  const l = side.length ? side.reduce((a, x) => x.size > a.size ? x : a) : undefined;
  return card(h`<div class="row g10"><span class="s18 w6 ${c.direction === "long" ? "up" : "down"}">سيناريو ${dirAr(c.direction)}</span><span class="s13 sub">${strategyAr[c.strategy]}</span><i class="gap"></i><span class="pill ${c.status === "active" && "dark"}">${statusAr[c.status]}</span></div>
    <div class="cells">${cell("نطاق الدخول", `${p(c.entryLow)} – ${p(c.entryHigh)}`)}${cell("الإلغاء", p(c.invalidation))}${c.targets.slice(0, 2).map((t, i) => cell(`الهدف ${i + 1}`, p(t.price), t.basis))}</div>
    <p class="s13">${c.statusNote ?? c.reason}</p>${e && h`<p class="s12 sub">قراءة Claude: ${e}</p>`}<i class="fill"></i>
    <div class="row g14 s11">${l && h`<span>أهم سيولة: ${iso(l.size)} عقد عند ${iso(p(l.price))}</span>`}${c.newsWarning && h`<span>${c.newsWarning}</span>`}<i class="gap"></i><span>حُدّث ${iso(Fmt.time(c.updatedAt))}</span></div>`, "scenario");
}
function liquidityCard(s: MarketSnapshot): Safe {
  const all = [...s.sellLiquidity, ...s.buyLiquidity], top = Math.max(1, ...all.map(l => l.size));
  const row = (l: LiquidityLevel) => { const c = l.side === "A" ? "down" : "up", p = text(s.symbol, l.price); return h`<div class="liq" title="${M.source(`سيولة ${l.side === "A" ? "بيع" : "شراء"} ${p}`)}"><div class="row">${num(p, "s15 w5 w96")}${num(signed(l.distance, s.symbol === "GC" ? 1 : 2), "s11")}<i class="gap"></i><span class="s11 ${l.state === "pulling" && "down"}">${liqAr[l.state]}</span>${num(l.size, `s15 w6 size ${c}`)}</div><div class="meter"><i class="bg-${c}" style="width:${(l.size / top * 100).toFixed(1)}%"></i></div></div>`; };
  return card(h`${title("السيولة المعلقة الظاهرة", "عقود")}${all.length ? h`<div>${s.sellLiquidity.map(row)}<div class="mid"><i></i>${num(s.price === undefined ? "—" : text(s.symbol, s.price), "s17 w6")}<i></i></div>${s.buyLiquidity.map(row)}</div>` : h`<div class="s13 sub mt">عمق السوق غير متاح الآن</div>`}`, "tall");
}
export function sessionsCard(s: MarketSnapshot, rows: SessionRange[] = s.sessions): Safe {
  const st = (b: BreakState) => h`<span class="s11 cut ${(b === "broken" || b === "rejected") && "ink"}">${breakAr[b]}</span>`, p = (v: number) => num(text(s.symbol, v), "s13 w5");
  return card(h`${title("الجلسات", "بتوقيت دبي")}${!rows.length && h`<div class="s13 sub">لا توجد بيانات جلسات بعد</div>`}<div class="table t6 s11">${["الجلسة", "الوقت", "القمة", "حالتها", "القاع", "حالته"].map(x => h`<span>${x}</span>`)}${rows.map(x => h`<i class="hr"></i>
    <span class="s13 ink ${x.active && "w6"}">${x.nameAr}${!x.complete && h` <span class="s10" title="لم تتوفر البيانات من بداية الجلسة">جزئي</span>`}</span>${num(`${Fmt.shortTime(x.start)}–${Fmt.shortTime(x.end)}`, "s11")}${p(x.high)}${st(x.highState)}${p(x.low)}${st(x.lowState)}`)}</div>`, "tall");
}
function timersCard(s: MarketSnapshot): Safe {
  const n = nowUs() + s.clockOffset, live = !M.closed && s.quality.lastRecv > 0 && nowUs() - s.quality.lastRecv < 60 * SEC;
  return card(h`${title("إغلاق الشمعة", "متزامن مع وقت البيانات")}<div class="timers">${FRAMES.map(([f, name]) => { const r = remaining(f, n); return h`<div><span class="s11">${name}</span>${num(live ? timerText(r) : "—", "s18 w5")}<div class="meter"><i class="bg-ink" style="width:${live ? ((1 - r / f) * 100).toFixed(1) : 0}%"></i></div></div>`; })}</div>`, "tall");
}
export function calendarCard(count = 5): Safe {
  const e = M.upcoming.slice(0, count);
  return card(h`${title("تقويم الأخبار المؤثرة", "بتوقيت دبي")}${!e.length && h`<div class="s13 sub">لا توجد مواعيد متاحة</div>`}<div class="table cal">${e.map((x, i) => h`${i > 0 && h`<i class="hr"></i>`}<span class="s12 sub">${iso(Fmt.arabicDay(x.time))}</span>${num(Fmt.shortTime(x.time), "s13 w5")}
    <span class="row g6 min" title="المصدر: ${x.source}"><span class="s13 cut ${x.impact === 1 && "w6"}">${iso(x.title)}</span>${x.impact === 1 && h`<span class="s10 down">تأثير عالٍ</span>`}</span><span class="s11 tab">${x.forecast ? `المتوقع ${iso(x.forecast)}` : until(x.time)}</span>`)}</div>`, "tall");
}
/** Half circle, buyers on the right as in the rest of the right to left screen. */
function dial(share?: number): Safe {
  const R = 67, L = Math.PI * R, a = Math.max(0, L * (1 - (share ?? 0)) - 1), arc = `M8 76 A${R} ${R} 0 0 1 142 76`;
  if (share === undefined) return h`<svg viewBox="0 0 150 80" aria-hidden="true"><path class="l-line" d="${arc}"/></svg>`;
  return h`<svg viewBox="0 0 150 80" aria-hidden="true"><path class="l-down" d="${arc}" style="stroke-dasharray:${a.toFixed(2)} 999"/><path class="l-up" d="${arc}" style="stroke-dasharray:0 ${(a + 2).toFixed(2)} 999"/><path class="needle" d="M21 76 L2 76" style="transform:rotate(${(180 * (1 - share)).toFixed(2)}deg)"/></svg>`;
}
/** Resting buy orders against resting sell orders. The bar in the price card is the other measure: executed volume. */
function gaugeCard(s?: MarketSnapshot): Safe {
  const b: BookPressure | undefined = s?.bookPressure, share = b && pct(b.buyShare) / 100; let t = "يحتاج عمق السوق من مصدر مدفوع. لا يوجد رقم تقديري.";
  if (b && s) { t = `ضمن ${iso(text(s.symbol, b.range))} من السعر. أوامر قد تُسحب، وليست احتمال نجاح.`; const d = b.before === undefined ? 0 : pct(b.buyShare) - pct(b.before); if (Math.abs(d) >= 5) t = `تحوّل نحو ${d > 0 ? "الشراء" : "البيع"} خلال دقيقة. ${t}`; }
  const side = (n: string, v: number | undefined, c: string) => h`<div class="side">${num(v ?? "—", `s16 w6 ${v === undefined ? "sub" : c}`)}<span class="s11">${n}</span></div>`;
  return card(h`${title("عداد ضغط السيولة", "أوامر معلقة")}<div class="gauge">${side("شراء", b?.bid, "up")}<div class="dial">${dial(share)}${share === undefined ? num("—", "s18 sub") : num(`${pct(Math.max(share, 1 - share))}%`, `s18 w6 ${share >= 0.5 ? "up" : "down"}`)}</div>${side("بيع", b?.ask, "down")}</div><p class="s11">${t}</p>`, "", M.source("ضغط السيولة"));
}
/** Where the app would look for a buy and for a sell. Numbers come from computed levels; confirmation comes only from a scenario. */
function zonesCard(s: MarketSnapshot): Safe {
  const p = (v: number) => text(s.symbol, v), row = (t: string, v: string, note?: string) => h`<div class="row g8 base"><span class="s11 w46">${t}</span>${num(v, "s14 w5")}${note && h`<span class="s10 cut">${iso(note)}</span>`}</div>`;
  const side = (z: EntryZone | undefined, d: Direction) => { const c = d === "long" ? "up" : "down"; return h`<div class="zone" title="${M.source(`منطقة ${d === "long" ? "شراء" : "بيع"}`)}"><div class="row between"><b class="s13 ${c}">${d === "long" ? "منطقة شراء" : "منطقة بيع"}</b>${z && z.distance !== 0 && num(signed(z.distance, s.symbol === "GC" ? 1 : 2), "s11", "المسافة من السعر الحالي")}</div>${z
    ? h`${num(`${p(z.low)} – ${p(z.high)}`, "s19 w6")}<div><span class="pill ${z.state === "confirmed" && `white-on bg-${c}`}">${zoneAr[z.state]}</span></div>${row("الإلغاء", p(z.invalidation))}${z.targets.map((t, i) => row(`الهدف ${i + 1}`, p(t.price), t.basis))}<p class="s12 sub">${zoneReason(z)}${z.againstTrend && " عكس اتجاه الساعة."}</p>` : h`<p class="s13 sub">لا توجد منطقة واضحة الآن</p>`}</div>`; };
  return card(h`${title("مناطق الدخول المحتملة", M.demo ? "محسوبة من أسعار وهمية" : undefined)}${s.zones.blocked !== undefined ? h`<div><div class="s17 w6">${M.closed ? "لا مناطق والسوق مغلق" : "لا مناطق الآن"}</div>${!M.closed && h`<p class="s13 sub">السبب: ${s.zones.blocked}</p>`}</div>` : h`<div class="zones">${side(s.zones.buy, "long")}<i class="v"></i>${side(s.zones.sell, "short")}</div>`}<i class="fill"></i><p class="s11">حساب آلي لم يُختبر على بيانات حقيقية، وليس نصيحة استثمارية. انتظر التأكيد.</p>`, "tall");
}
/** Free mode: a reference price that is clearly not the futures contract, and nothing derived from it. */
function freeCard(): Safe {
  const q = M.out?.free[M.sym], err = M.out?.freeErrors[M.sym], old = !q || nowUs() - q.sourceTime > (M.sym === "GC" ? 120 : 300) * SEC, c = q?.changePct;
  return card(h`<div class="head"><div><div class="s13 sub">${q ? iso(q.instrument) : nameAr(M.sym)}</div>${num(q ? Fmt.number(q.price, 2) : "—", `price ${old && "sub"}`)}</div><div class="end">${c !== undefined && h`${num(change(c), `s18 ${c >= 0 ? "up" : "down"}`)}<div class="s11">مقارنة مع الإغلاق السابق</div>`}<span class="pill">سعر مرجعي مجاني</span></div></div>
    ${q && h`<p class="s12">هذا ليس سعر عقد ${iso(M.sym)}. المصدر ${iso(q.source)}، آخر تحديث من المصدر ${iso(Fmt.dateTime(q.sourceTime))} بتوقيت دبي.</p>`}${err && h`<p class="s12 down">${iso(err)}</p>`}<i class="hr"></i>
    <p class="s13 sub">السيناريوهات والسيولة والجلسات تحتاج سعر العقد نفسه وعمق السوق من مصدر مدفوع، ولذلك هي متوقفة.</p><div class="row g16">${button("open", "تغيير المصدر", "dark small", false, "settings")}${button("simulate", "تجربة بأسعار وهمية", "link sub", false, "on")}</div>`);
}
/** Free mode has no zones. It may show where the last finished day turned, which is a fact and not an entry. */
function freeLevelsCard(): Safe {
  const l = M.out?.freeLevels[M.sym], gc = M.sym === "GC", v = (t: string, x: number) => cell(t, Fmt.number(x, 2), undefined, "s17 w5");
  return card(h`${title("مناطق الدخول المحتملة")}<p class="s13">لا يصدرها المصدر المجاني، لأنها تحتاج صفقات عقد ${iso(M.sym)} وعمق السوق.</p><i class="hr"></i>${l
    ? h`<div class="cells">${v("أعلى سعر", l.high)}${v("الإغلاق", l.close)}${v("أدنى سعر", l.low)}</div><p class="s11">مستويات مرجعية من آخر يوم مكتمل، ${iso(l.day)}. المصدر ${iso(l.source)}. هذه مستويات ${gc ? "الأونصة الفورية" : `صندوق ${iso("QQQ")}`} وليست مناطق دخول.</p>`
    : h`<p class="s12 sub">لعرض أعلى وأدنى سعر لليوم السابق، أضف مفتاح ${iso(gc ? "gold-api.com" : "Twelve Data")} المجاني من الإعدادات.</p>`}`);
}
function body(): Safe {
  if (M.noSource) return h`${noSourceCard()}${calendarCard()}`;
  if (M.free) return h`${M.closed && closedStrip(false)}<div class="two">${freeCard()}${gaugeCard()}</div>${freeLevelsCard()}${calendarCard(5)}`;
  const s = M.market; if (!s) return h`<div class="wait sub">${feedText(M.feed)}</div>`;
  // Old values stay visible for reference, but faded, so nobody reads them as current.
  const old = s.price !== undefined && nowUs() - s.quality.lastRecv > 15 * SEC;
  return h`${M.closed ? closedStrip(s.price !== undefined) : !s.quality.ok && stopStrip(s)}<div class="two"><div class="col"><div class="${old && "old"}">${priceCard(s)}</div>${zonesCard(s)}${s.scenario ? scenarioCard(s) : calendarCard(3)}</div><div class="col ${old && "old"}">${gaugeCard(s)}${liquidityCard(s)}</div></div><div class="two">${sessionsCard(s)}${timersCard(s)}</div>`;
}
export const mainView = () => h`<div class="scroll"><main class="${M.demo && "sim"}">${topBar()}${newsStrip()}${M.demo && demoStrip()}${body()}</main></div>${M.demo && h`<div class="frame"></div>`}`;
