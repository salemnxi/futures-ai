import SwiftUI
import SFCore

struct DetailsView: View {
    enum Tab: String, CaseIterable { case flow = "التدفق", sessions = "الجلسات", evidence = "الأدلة", related = "الأسواق والأخبار", source = "مصدر القيم", tests = "الاختبارات", log = "السجل" }
    @Environment(AppModel.self) private var m
    @State var tab: Tab = .flow
    var body: some View {
        @Bindable var m = m
        VStack(spacing: 14) {
            HStack { Choice(items: Tab.allCases.map { ($0, $0.rawValue) }, sel: $tab); Spacer(); Choice(items: SFCore.Symbol.allCases.map { ($0, $0.rawValue) }, sel: $m.symbol) }
            if m.isDemo { DemoStrip() } else if m.noSource { Text("لا يوجد مصدر بيانات متصل، لذلك لا توجد قيم للعرض.").font(.system(size: 13)).foregroundStyle(Color.sub).card(14) }
            ScrollView {
                VStack(spacing: 14) {
                    if let s = m.market {
                        switch tab {
                        case .flow: FlowTab(s: s)
                        case .sessions: SessionsCard(s: s, rows: s.sessions + s.extendedSessions)
                        case .evidence: EvidenceTab(s: s)
                        case .related: RelatedTab(s: s)
                        case .source: SourceTab(s: s)
                        case .tests: TestsTab()
                        case .log: LogTab()
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .top)
            }
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Color.bg)
    }
}
struct KV: View {
    var k: String, v: String
    var body: some View { VStack(alignment: .leading, spacing: 3) { Text(ltr(k)).font(.system(size: 11)).foregroundStyle(Color.sub); Num(v, 15, .medium) }.frame(maxWidth: .infinity, alignment: .leading) }
}
struct FlowTab: View {
    var s: MarketSnapshot
    private func p(_ v: Double?) -> String { v.map(s.symbol.text) ?? "—" }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Title(t: "توزيع حجم اليوم")
            HStack { KV(k: "VWAP", v: p(s.profile?.vwap)); KV(k: "POC", v: p(s.profile?.poc)); KV(k: "VAH", v: p(s.profile?.vah)); KV(k: "VAL", v: p(s.profile?.val)); KV(k: "الحجم", v: s.profile.map { Fmt.number(Double($0.volume), 0) } ?? "—") }
            Divider().overlay(Color.line)
            HStack { KV(k: "دلتا آخر دقيقة", v: signed(Double(s.flow.delta1m), 0)); KV(k: "الدلتا التراكمية", v: signed(Double(s.flow.cvd), 0)); KV(k: "ATR 1 د", v: p(s.context.atr1)); KV(k: "ATR 5 د", v: p(s.context.atr5)); KV(k: "ATR 15 د", v: p(s.context.atr15)) }
            if let c = s.bookCoverage { Text("نطاق العمق المستلم: \(ltr(c))").font(.system(size: 11)).foregroundStyle(Color.sub) }
        }.card()
        marks("سيولة منفّذة: أعلى تركّز اليوم", s.flow.topExecuted, dir: false)
        marks("امتصاص", s.flow.absorptions)
        marks("أوامر مخفية (Iceberg)", s.flow.icebergs)
        marks("سحب سيولة", s.flow.sweeps)
        marks("تباعد الدلتا", s.flow.divergences)
    }
    private func marks(_ t: String, _ a: [FlowMark], dir: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(t: t)
            if a.isEmpty { Text("لا شيء مرصود").font(.system(size: 12)).foregroundStyle(Color.sub) }
            ForEach(Array(a.suffix(6).reversed().enumerated()), id: \.offset) { _, x in
                HStack(spacing: 14) {
                    if dir { Num(Fmt.time(x.ts), 11, .regular, .sub) }
                    Num(s.symbol.text(x.price), 13, .medium).frame(width: 90, alignment: .leading)
                    if x.size > 0 { Num("\(x.size)", 13, .medium).frame(width: 56, alignment: .leading) }
                    if dir { Text(x.direction.nameAr).font(.system(size: 12)).foregroundStyle(x.direction == .long ? Color.up : Color.down) }
                    Text(x.note).font(.system(size: 12)).foregroundStyle(Color.sub)
                    Spacer()
                    Text(x.estimated ? "تقدير" : "مرصود").font(.system(size: 11)).foregroundStyle(Color.sub)
                }
            }
        }.card(16)
    }
}
struct EvidenceTab: View {
    var s: MarketSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Title(t: "أدلة السيناريو الحالي")
            if let c = s.scenario {
                Text(ltr("\(c.strategy.nameAr)، \(c.direction.nameAr)، \(c.status.nameAr)")).font(.system(size: 13))
                ForEach(Array(c.evidence.enumerated()), id: \.offset) { _, e in
                    HStack { Image(systemName: e.met ? "checkmark" : "minus").font(.system(size: 11, weight: .semibold)).foregroundStyle(e.met ? Color.up : Color.sub).frame(width: 16)
                        Text(e.name).font(.system(size: 13)); Spacer(); if e.required { Text("شرط أساسي").font(.system(size: 11)).foregroundStyle(Color.sub) } }
                }
            } else { Text("لا يوجد سيناريو الآن").font(.system(size: 12)).foregroundStyle(Color.sub) }
        }.card()
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "المخاطر والسياق")
            Text("اتجاه 5 د: \(t(s.context.trend5))، 15 د: \(t(s.context.trend15))، ساعة: \(t(s.context.trend60))").font(.system(size: 13))
            ForEach(s.context.riskNotes, id: \.self) { Text($0).font(.system(size: 13)) }
        }.card()
    }
    private func t(_ v: Int) -> String { v > 0 ? "صاعد" : v < 0 ? "هابط" : "غير محدد" }
}
struct RelatedTab: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "الأسواق المرتبطة", note: "ارتباط متحرك لعوائد الدقيقة، ولا يُفترض ثباته")
            if s.context.intermarket.isEmpty { Text("غير متاح من المصدر الحالي").font(.system(size: 12)).foregroundStyle(Color.sub) }
            ForEach(s.context.intermarket) { r in
                HStack { Num(r.id, 13, .medium); Num(signed(r.changePct, 2) + "%"); Spacer()
                    if let c = r.correlation { Text("ارتباط \(signed(c, 2))\(abs(c) >= 0.5 ? "، مؤثر الآن" : "")").font(.system(size: 12)) } else { Text("عينة \(ltr("\(r.samples)")) من 60").font(.system(size: 12)).foregroundStyle(Color.sub) } }
            }
        }.card()
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "التقويم والأخبار")
            if m.upcoming.isEmpty && m.headlines.isEmpty { Text("المصدر: \(m.out?.newsState.nameAr ?? "غير متصل")").font(.system(size: 12)).foregroundStyle(Color.sub) }
            ForEach(m.headlines + m.upcoming) { x in
                HStack(alignment: .firstTextBaseline) { Num(Fmt.dateTime(x.time), 11, .regular, .sub); Text(ltr(x.title)).font(.system(size: 12, weight: x.impact == 1 ? .semibold : .regular)); Spacer()
                    if x.actual != nil || x.forecast != nil || x.previous != nil { Num("\(x.actual ?? "—") / \(x.forecast ?? "—") / \(x.previous ?? "—")", 11, .regular, .sub).help("الفعلي / المتوقع / السابق") }
                    Num(x.source, 11, .regular, .sub) }
            }
        }.card()
        if !m.settings.levels.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Title(t: "مستويات مستوردة منك", note: "للعرض فقط، لا تدخل في السيناريوهات")
                ForEach(m.settings.levels) { l in HStack { Num(l.instrument, 12, .medium); Text(l.name).font(.system(size: 12)); Spacer(); Num(Fmt.number(l.price, 2)) } }
            }.card()
        }
    }
}
struct SourceTab: View {
    var s: MarketSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "المصدر")
            HStack { KV(k: "المزوّد", v: s.source?.provider ?? "—"); KV(k: "العقد", v: s.source?.contract ?? "—"); KV(k: "النوع", v: s.source?.kind.nameAr ?? "—"); KV(k: "آخر حدث (دبي)", v: s.quality.lastEvent > 0 ? Fmt.time(s.quality.lastEvent) : "—"); KV(k: "وصل (دبي)", v: s.quality.lastRecv > 0 ? Fmt.time(s.quality.lastRecv) : "—") }
        }.card()
        VStack(alignment: .leading, spacing: 10) {
            Title(t: "كل قيمة ومصدرها")
            ForEach(s.provenance) { p in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(p.id).font(.system(size: 12, weight: .medium)).frame(width: 170, alignment: .leading)
                    Num(p.value, 12).frame(width: 150, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) { Text(p.method).font(.system(size: 11)); Text(p.source).font(.system(size: 11)).foregroundStyle(Color.sub) }
                    Spacer(); Num(Fmt.time(p.eventTime), 11, .regular, .sub)
                }
            }
        }.card()
    }
}
struct TestsTab: View {
    @Environment(AppModel.self) private var m
    @State private var reports: [BacktestReport] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "قاعدة العرض")
            Text("تظهر نتائج الأداء فقط من بيانات سوق تاريخية، وبعد \(StatisticalValidation.minSample) صفقة على الأقل في فترة اختبار لم تُستخدم في المعايرة. تُشغّل الاختبارات بالأداة futures-cli كما في الدليل.").font(.system(size: 12)).foregroundStyle(Color.sub)
        }.card()
        if reports.isEmpty { Text("لا توجد نتائج محفوظة").font(.system(size: 13)).foregroundStyle(Color.sub).card() }
        ForEach(reports) { r in
            VStack(alignment: .leading, spacing: 10) {
                Title(t: "\(r.symbol.rawValue)، \(r.kind.nameAr)", note: "\(r.firstDate) – \(r.lastDate)")
                if r.displayable {
                    table([r.overall] + r.byStrategy + r.bySession + r.byRegime + r.byNews)
                    Button("استخدام إعدادات هذه المعايرة مع \(r.symbol.rawValue)") { var s = m.settings; var c = r.config; c.requireBook = true; s.configs[r.symbol.rawValue] = c; m.apply(s) }.disabled(!r.calibrated)
                } else { Text("حُجبت نتائج الأداء: \(r.kind == .historical ? "العينة \(r.trades) صفقة وغير كافية" : "البيانات محاكاة")").font(.system(size: 12)) }
                ForEach(r.notes, id: \.self) { Text($0).font(.system(size: 11)).foregroundStyle(Color.sub) }
            }.card()
        }
        Color.clear.frame(height: 0).onAppear { reports = Backtester.loadAll() }
    }
    private func label(_ id: String) -> String {
        StrategyID(rawValue: id)?.nameAr ?? ["all": "الإجمالي", "asia": "آسيا", "london": "لندن", "newyork": "نيويورك", "other": "خارج الجلسات", "trend": "اتجاه", "range": "نطاق عرضي", "news": "قرب خبر", "quiet": "دون أخبار"][id] ?? id
    }
    private func table(_ s: [Stats]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
            GridRow { ForEach(["", "صفقات", "الهدف قبل الإلغاء", "مجال 95%", "متوسط R", "متوسط $", "المدة د"], id: \.self) { Text($0).font(.system(size: 11)).foregroundStyle(Color.sub) } }
            ForEach(s) { x in
                GridRow {
                    Text(label(x.id)).font(.system(size: 12)); Num("\(x.n)")
                    if x.sufficient { Num("\(pct(x.hitRate ?? 0))%"); Num("\(pct(x.hitLow ?? 0))–\(pct(x.hitHigh ?? 0))%"); Num(signed(x.meanR ?? 0, 2)); Num(signed(x.meanUSD ?? 0, 0)); Num(Fmt.number(x.medianMinutes ?? 0, 0)) }
                    else { Text("عينة غير كافية").font(.system(size: 11)).foregroundStyle(Color.sub).gridCellColumns(5) }
                }
            }
        }
    }
}
struct LogTab: View {
    @Environment(AppModel.self) private var m
    @State private var rows: [Store.LogRow] = []
    @State private var scen: [Scenario] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Title(t: "سجل التشغيل والأخطاء", note: "المفاتيح لا تُكتب هنا"); Spacer(); Button("تحديث", action: load) }
            ForEach(rows) { r in HStack(alignment: .firstTextBaseline, spacing: 10) { Num(Fmt.dateTime(r.ts), 11, .regular, .sub); Text(r.message).font(.system(size: 12)).foregroundStyle(r.level == "info" ? Color.ink : Color.down); Spacer() } }
        }.card().onAppear(perform: load)
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "آخر السيناريوهات")
            if scen.isEmpty { Text("لا توجد سيناريوهات مسجلة بعد").font(.system(size: 12)).foregroundStyle(Color.sub) }
            ForEach(Array(scen.enumerated()), id: \.offset) { _, s in HStack(spacing: 10) { Num(Fmt.dateTime(s.updatedAt), 11, .regular, .sub); Text(ltr("\(s.symbol.rawValue)، \(s.strategy.nameAr)، \(s.direction.nameAr)، \(s.status.nameAr)")).font(.system(size: 12)); Text(s.statusNote ?? "").font(.system(size: 11)).foregroundStyle(Color.sub); Spacer() } }
        }.card()
    }
    private func load() { guard let st = m.hub.store else { return }; rows = st.logs(80); scen = st.scenarios(30) }
}
