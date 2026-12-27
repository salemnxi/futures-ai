import SwiftUI
import UniformTypeIdentifiers
import SFCore

struct SettingsView: View {
    @Environment(AppModel.self) private var m
    @State private var d = AppSettings()
    @State var tab = 0
    @State private var sym: SFCore.Symbol = .GC
    var body: some View {
        VStack(spacing: 14) {
            Choice(items: [(0, "المصدر والمفاتيح"), (1, "التحليل"), (2, "الجلسات"), (3, "التنبيهات"), (4, "الأخبار وClaude"), (5, "استيراد مستويات")], sel: $tab)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab { case 0: source; case 1: analysis; case 2: sessions; case 3: alerts; case 4: news; default: levels }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("إعادة التطبيق تعيد الاتصال بالمصدر.").font(.system(size: 11)).foregroundStyle(Color.sub); Spacer()
                Button("تراجع") { d = m.settings }.disabled(d == m.settings)
                Button("حفظ وتطبيق") { m.apply(d) }.keyboardShortcut(.defaultAction).disabled(d == m.settings || !valid)
            }
        }.padding(18).background(Color.bg).onAppear { d = m.settings }
    }
    private var valid: Bool { d.sessions.allSatisfy { TimeZone(identifier: $0.tz) != nil && $0.startMin != $0.endMin } && d.bridgePort >= 1024 }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 11)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var source: some View {
        VStack(alignment: .leading, spacing: 10) {
            Title(t: "مصدر بيانات السوق")
            pick([.free], "مجاني", "أونصة الذهب الفورية من gold-api.com دون مفتاح، وصندوق QQQ بدل ناسداك من Twelve Data بمفتاح مجاني تنشئه أنت على twelvedata.com. أسعار مرجعية فقط، دون سيناريوهات أو سيولة أو مناطق دخول. مفتاح gold-api.com مجاني واختياري، ويضيف أعلى وأدنى سعر لليوم السابق.")
            pick([.databento, .bridge], "مدفوع", "سعر العقد نفسه مع الصفقات وعمق السوق، وبه تعمل السيناريوهات وعداد السيولة. يحتاج اشتراكك أنت، والتطبيق لا يشتري شيئاً.")
            pick([.none], "بلا أسعار", nil)
        }.card()
        VStack(alignment: .leading, spacing: 10) {
            Title(t: "المحاكاة")
            note("لتجربة شكل التطبيق فقط. أسعارها وهمية، وتتوقف عند إغلاق التطبيق، وتُحفظ في ملف منفصل.")
            Button(m.simulating ? "إيقاف المحاكاة" : "تشغيل المحاكاة") { m.simulate(!m.simulating) }
        }.card()
        VStack(alignment: .leading, spacing: 12) {
            Title(t: "المفاتيح", note: "تُحفظ في سلسلة مفاتيح macOS فقط")
            ForEach(SecretID.allCases, id: \.self) { KeyRow(id: $0) }
            note("التطبيق يقرأ بيانات السوق فقط. لا توجد فيه أي وظيفة لإرسال أوامر تداول.")
        }.card()
        VStack(alignment: .leading, spacing: 10) {
            Title(t: "الجسر المحلي لإضافتي Bookmap وATAS")
            HStack { Text("المنفذ على هذا الجهاز فقط").font(.system(size: 12)); TextField("", value: $d.bridgePort, format: .number.grouping(.never)).frame(width: 80).environment(\.layoutDirection, .leftToRight) }
            note("تقرأ الإضافة رمز الاتصال من الملف bridge-token في مجلد بيانات التطبيق. لا يُفتح أي منفذ خارج الجهاز.")
            Button("إظهار مجلد بيانات التطبيق") { try? AppPaths.ensure(); _ = try? BridgeServer.loadToken(); NSWorkspace.shared.open(AppPaths.root) }
        }.card()
    }
    @ViewBuilder private func pick(_ c: [SourceChoice], _ t: String, _ n: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(t).font(.system(size: 12, weight: .semibold))
            ForEach(c, id: \.self) { x in
                Button { d.source = x } label: { HStack(spacing: 7) { Image(systemName: d.source == x ? "largecircle.fill.circle" : "circle").foregroundStyle(d.source == x ? Color.up : Color.sub); Text(ltr(x.nameAr)).font(.system(size: 13)) } }.buttonStyle(.plain).accessibilityAddTraits(d.source == x ? .isSelected : [])
            }
            if let n { note(n) }
        }.padding(.vertical, 3)
    }
    @ViewBuilder private var analysis: some View {
        let c = Binding(get: { d.configs[sym.rawValue] ?? .defaults(sym) }, set: { d.configs[sym.rawValue] = $0 })
        Choice(items: SFCore.Symbol.allCases.map { ($0, $0.rawValue) }, sel: $sym)
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "النماذج المراقبة")
            ForEach(StrategyID.allCases, id: \.self) { s in Toggle(s.nameAr, isOn: Binding(get: { c.wrappedValue.enabled.contains(s) }, set: { if $0 { c.wrappedValue.enabled.insert(s) } else { c.wrappedValue.enabled.remove(s) } })) }
        }.card()
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "الحدود", note: c.wrappedValue.calibratedFrom.map { "معايرة على \($0)" } ?? "قيم بداية لم تُعاير بعد على بيانات تاريخية")
            Stepper("مجموعات الأدلة المطلوبة: \(ltr("\(c.wrappedValue.minEvidenceGroups)"))", value: c.minEvidenceGroups, in: 3...5)
            Stepper("ضغط التأكيد: \(ltr("\(pct(c.wrappedValue.pressureConfirm))%"))", value: c.pressureConfirm, in: 0.5...0.8, step: 0.01)
            Stepper("أقل نسبة هدف إلى مخاطرة: \(ltr(Fmt.number(c.wrappedValue.minRewardRisk, 1)))", value: c.minRewardRisk, in: 1...4, step: 0.1)
            Stepper("إيقاف الإشارات بعد انقطاع: \(ltr("\(Int(c.wrappedValue.staleAfterSec))")) ثانية", value: c.staleAfterSec, in: 5...60, step: 5)
            Stepper("المنع قبل الخبر المهم: \(ltr("\(Int(c.wrappedValue.newsBlockBeforeMin))")) دقيقة", value: c.newsBlockBeforeMin, in: 0...60, step: 5)
            Stepper("العمولة لكل جهة: \(ltr("$" + Fmt.number(c.wrappedValue.commissionPerSide, 2)))", value: c.commissionPerSide, in: 0...20, step: 0.25)
            Stepper("الانزلاق: \(ltr("\(c.wrappedValue.slippageTicks)")) تك", value: c.slippageTicks, in: 0...10)
            Button("القيم الافتراضية") { c.wrappedValue = .defaults(sym) }
        }.card()
    }
    @ViewBuilder private var sessions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Title(t: "تعريف الجلسات", note: "بالوقت المحلي لكل مدينة")
            ForEach($d.sessions) { $s in
                HStack { Text(s.nameAr).frame(width: 70, alignment: .leading); minute($s.startMin); Text("إلى"); minute($s.endMin); Num(s.tz, 11, .regular, .sub); Spacer() }
            }
            note("يُضبط التوقيت الصيفي تلقائياً لكل مدينة، والعرض دائماً بتوقيت دبي. اليوم الكامل يتبع يوم البورصة من 17:00 إلى 16:00 بتوقيت شيكاغو.")
            Button("القيم الافتراضية") { d.sessions = SessionDef.defaults }
        }.card()
    }
    private func minute(_ b: Binding<Int>) -> some View { Stepper(ltr(String(format: "%02d:%02d", b.wrappedValue / 60, b.wrappedValue % 60)), value: b, in: 0...1425, step: 15).monospacedDigit() }
    @ViewBuilder private var alerts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "إشعارات macOS")
            ForEach(AlertKind.allCases, id: \.self) { k in Toggle(k.nameAr, isOn: Binding(get: { d.alerts.contains(k) }, set: { if $0 { d.alerts.insert(k) } else { d.alerts.remove(k) } })) }
            note("يُمنع تكرار التنبيه نفسه، وتوجد مهلة بين التنبيهات المتشابهة.")
            if m.notificationsDenied { Text("الإشعارات غير مسموحة. فعّلها من إعدادات النظام، ثم الإشعارات، ثم Futures AI.").font(.system(size: 12)).foregroundStyle(Color.down) }
        }.card()
    }
    @ViewBuilder private var news: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "الأخبار والتقويم")
            Picker("", selection: $d.newsSource) { Text("مجاني: مواعيد وبيانات رسمية من الجهات الأمريكية").tag(NewsSource.official); Text(ltr("مدفوع: FinancialJuice، أخبار عاجلة وتقويم مع المتوقع والفعلي")).tag(NewsSource.financialJuice) }.pickerStyle(.radioGroup).labelsHidden()
            if d.newsSource == .financialJuice { Picker("ما يشمله اشتراكك", selection: $d.newsChannel) { Text("التقويم").tag(FinancialJuiceClient.Channel.calendar); Text("الأخبار").tag(FinancialJuiceClient.Channel.news); Text("كلاهما").tag(FinancialJuiceClient.Channel.both) }.frame(width: 280) }
            note("المجاني يعرض بيانات الفيدرالي ومكتب التحليل الاقتصادي بعد نشرها بدقائق، ولا يشمل الأخبار العاجلة أو الجيوسياسية أو الأرقام المتوقعة.")
        }.card()
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "Claude")
            Toggle("شرح السيناريو النشط بجملة أو جملتين", isOn: $d.claudeEnabled)
            note("يُرسل ملخص قيم محسوبة إلى Anthropic، دون صفقات خام أو دفتر أوامر. طلب واحد لكل سيناريو نشط، ويُحسب على حسابك. يُرفض أي رد يحتوي رقماً غير موجود في الملخص. عند رفض النموذج الأساسي للطلب، قد تجيب Anthropic بنموذج بديل. تحتفظ Anthropic بالطلبات 30 يوماً لهذا النموذج.")
        }.card()
    }
    @State private var importError: String?
    @ViewBuilder private var levels: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "مستويات صدّرتها من اشتراكك", note: "مثل SpotGamma")
            note("ملف CSV بثلاثة أعمدة: instrument,name,price. تُعرض في صفحة التفاصيل كما هي ولا تدخل في السيناريوهات.")
            HStack {
                Button("اختيار ملف…") {
                    let p = NSOpenPanel(); p.allowedContentTypes = [.commaSeparatedText, .plainText]
                    guard p.runModal() == .OK, let u = p.url else { return }
                    do { d.levels = try LevelImport.parse(String(contentsOf: u, encoding: .utf8)); importError = nil } catch { importError = error.localizedDescription }
                }
                Button("مسح") { d.levels = [] }.disabled(d.levels.isEmpty)
                Text("\(ltr("\(d.levels.count)")) مستوى").font(.system(size: 12))
            }
            if let e = importError { Text(e).font(.system(size: 12)).foregroundStyle(Color.down) }
        }.card()
    }
}
struct KeyRow: View {
    @Environment(AppModel.self) private var m
    var id: SecretID
    @State private var text = ""
    @State private var saved = false
    @State private var failed = false
    var body: some View {
        HStack(spacing: 10) {
            Text(ltr(id.nameAr)).font(.system(size: 12, weight: .medium)).frame(width: 110, alignment: .leading)
            SecureField(saved ? "محفوظ" : "الصق المفتاح هنا", text: $text).textFieldStyle(.roundedBorder)
            Button("حفظ") { failed = !Keychain.set(text, id.rawValue); text = ""; saved = Keychain.has(id.rawValue); if !failed { m.reconnect() } }.disabled(text.isEmpty)
            Button("حذف") { Keychain.remove(id.rawValue); saved = Keychain.has(id.rawValue) }.disabled(!saved)
            if failed { Text("تعذر الحفظ").font(.system(size: 11)).foregroundStyle(Color.down) }
        }.onAppear { saved = Keychain.has(id.rawValue) }
    }
}
