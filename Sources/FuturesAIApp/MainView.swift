import SwiftUI
import SFCore

struct MainView: View {
    @Environment(AppModel.self) private var m
    var body: some View {
        ScrollView { content.padding(20) }.scrollBounceBehavior(.basedOnSize).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.bg)
            .overlay { if m.isDemo { Rectangle().strokeBorder(Color.ink, lineWidth: 5).allowsHitTesting(false) } }
    }
    /// Old values stay visible for reference, but faded, so nobody reads them as current.
    private func fade(_ s: MarketSnapshot) -> Double { s.price != nil && nowNs() - s.quality.lastRecv > 15 * nsPerSec ? 0.4 : 1 }
    private var content: some View {
        VStack(spacing: 14) {
            TopBar()
            NewsStrip()
            if m.isDemo { DemoStrip() }
            if m.noSource { NoSourceCard(); CalendarCard() }
            else if m.isFree {
                if let c = m.closed { ClosedStrip(state: c, hasPrice: false) }
                HStack(alignment: .top, spacing: 14) { FreeCard().frame(maxHeight: .infinity); GaugeCard(s: nil, fill: true).frame(width: 380) }.fixedSize(horizontal: false, vertical: true)
                FreeLevelsCard()
                CalendarCard(count: 5)
            }
            else if let s = m.market {
                if let c = m.closed { ClosedStrip(state: c, hasPrice: s.price != nil) }
                else if !s.quality.ok { StopStrip(s: s) }
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) { PriceCard(s: s).opacity(fade(s)); ZonesCard(s: s).frame(maxHeight: .infinity); if s.scenario != nil { ScenarioCard(s: s) } else { CalendarCard(count: 3) } }
                    VStack(spacing: 14) { GaugeCard(s: s); LiquidityCard(s: s).frame(maxHeight: .infinity) }.frame(width: 380).opacity(fade(s))
                }.fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 14) {
                    SessionsCard(s: s).frame(maxHeight: .infinity)
                    TimersCard(s: s).frame(width: 380).frame(maxHeight: .infinity)
                }.fixedSize(horizontal: false, vertical: true)
            } else {
                Text(m.feed.nameAr).foregroundStyle(Color.sub).padding(.top, 260)
            }
        }.frame(maxWidth: .infinity)
    }
}

struct TopBar: View {
    @Environment(AppModel.self) private var m
    @Environment(\.openWindow) private var open
    private var status: (String, Color) {
        if m.noSource { return (m.closed?.nameAr ?? "لا يوجد مصدر", .sub) }
        if m.isFree { return m.out?.free[m.symbol] == nil ? ("لا يوجد سعر", .down) : ("سعر مرجعي، دون إشارات", .sub) }
        if m.isDemo { return m.feed == .connected ? ("محاكاة تعمل", .sub) : (m.feed.nameAr, .sub) }
        switch m.feed {
        case .connected:
            let c = CMECalendar.state(nowNs())
            if !c.isTrading { return (c.nameAr, .sub) }
            guard let s = m.market, s.quality.ok else { return ("متصل، البيانات غير مكتملة", .down) }
            return ("متصل\(s.quality.latencyMs.map { "، التأخر \(ltr("\(Int(max(0, $0))) ms"))" } ?? "")", .up)
        case .failed, .reconnecting: return (m.feed.nameAr, .down)
        default: return (m.feed.nameAr, .sub)
        }
    }
    var body: some View {
        @Bindable var m = m
        ZStack {
            Choice(items: SFCore.Symbol.allCases.map { ($0, $0.rawValue) }, sel: $m.symbol, size: 14)
            HStack(spacing: 14) {
                Text("Futures AI").font(.system(size: 17, weight: .semibold))
                Spacer()
                HStack(spacing: 6) { Circle().fill(status.1).frame(width: 7, height: 7); Text(status.0).font(.system(size: 12)).foregroundStyle(Color.sub) }.help(m.feed.detail ?? "")
                Button { open(id: "details") } label: { Text("التفاصيل").font(.system(size: 12)) }.buttonStyle(.plain)
                SettingsLink { Text("الإعدادات").font(.system(size: 12)) }.buttonStyle(.plain)
            }
        }
    }
}
struct DemoStrip: View {
    @Environment(AppModel.self) private var m
    var body: some View {
        HStack(spacing: 12) {
            Text("محاكاة").font(.system(size: 15, weight: .bold))
            Text("أسعار وهمية لتجربة التطبيق. ليست أسعار السوق ولا تصلح للتداول.").font(.system(size: 13))
            Spacer()
            Button { m.simulate(false) } label: { Text("إيقاف المحاكاة").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.ink).padding(.horizontal, 12).padding(.vertical, 5).background(.white, in: Capsule()) }.buttonStyle(.plain)
        }.foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 10).background(Color.ink, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
/// When the exchange opens next, in Dubai time, with a countdown.
struct OpensAt: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let n = nowNs(), o = CMECalendar.nextOpen(n), s = max(0, (o - n) / nsPerSec)
            Text("يفتح \(ltr(Fmt.arabicDay(o))) الساعة \(ltr(Fmt.shortTime(o))) بتوقيت دبي، بعد \(ltr(String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)))" as String).monospacedDigit()
        }
    }
}
struct NoSourceCard: View {
    @Environment(AppModel.self) private var m
    var body: some View {
        VStack(spacing: 16) {
            Text(m.closed.map { $0 == .weekend || $0 == .dailyBreak ? "السوق مغلق" : $0.nameAr } ?? "السوق مفتوح").font(.system(size: 34, weight: .semibold))
            if m.closed != nil { OpensAt().font(.system(size: 15)) }
            Rectangle().fill(Color.line).frame(width: 220, height: 1).padding(.vertical, 10)
            Text("لا يوجد مصدر بيانات متصل").font(.system(size: 17, weight: .medium))
            Text("لا يعرض التطبيق أي سعر حتى تربط مصدراً مرخصاً، مثل Databento أو Bookmap أو ATAS.").font(.system(size: 13)).foregroundStyle(Color.sub)
            HStack(spacing: 16) {
                SettingsLink { Text("ربط مصدر").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 9).background(Color.ink, in: Capsule()) }.buttonStyle(.plain)
                Button { m.simulate(true) } label: { Text("تجربة بأسعار وهمية").font(.system(size: 13)).foregroundStyle(Color.sub) }.buttonStyle(.plain)
            }.padding(.top, 6)
        }.frame(maxWidth: .infinity, minHeight: 380).background(Color.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.line))
    }
}
struct ClosedStrip: View {
    var state: CMECalendar.State, hasPrice: Bool
    var body: some View {
        HStack(spacing: 10) {
            Text(state.nameAr).font(.system(size: 13, weight: .semibold)); OpensAt().font(.system(size: 12))
            if hasPrice { Text("السعر المعروض هو آخر سعر قبل الإغلاق.").font(.system(size: 12)).foregroundStyle(Color.sub) }
            Spacer()
        }.padding(.horizontal, 14).padding(.vertical, 10).background(Color.line, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
struct StopStrip: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("الإشارات متوقفة").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.down)
            Text((s.quality.reasons + [m.feed.detail].compactMap { $0 }).joined(separator: "، ")).font(.system(size: 12)).foregroundStyle(Color.ink)
            Spacer()
        }.padding(.horizontal, 14).padding(.vertical, 10).background(Color.down.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.down.opacity(0.25)))
    }
}

struct PriceCard: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot
    var body: some View {
        @Bindable var m = m
        let w = s.pressure.first { $0.minutes == m.pressureWindow }
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ltr(m.isDemo ? "\(s.symbol.nameAr)، سعر وهمي" : "\(s.symbol.nameAr)، \(s.source?.contract ?? s.symbol.rawValue)")).font(.system(size: 12)).foregroundStyle(Color.sub)
                    Num(s.price.map(s.symbol.text) ?? "—", 46, .semibold, s.quality.ok ? .ink : .sub).help(m.source(of: "السعر الحالي"))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    if let c = s.changePct { Num((c > 0 ? "+" : c < 0 ? "-" : "") + Fmt.number(abs(c), 2) + "%", 18, .medium, c >= 0 ? .up : .down) } else { Num("—", 18, .medium, .sub) }
                    Text(s.changeBasis.map { "مقارنة مع \($0)" } ?? "لا يوجد سعر مرجعي بعد").font(.system(size: 11)).foregroundStyle(Color.sub)
                    Text(s.context.marketState).font(.system(size: 12, weight: .medium))
                }
            }
            VStack(spacing: 8) {
                HStack {
                    if let b = w?.buyShare {
                        HStack(spacing: 5) { Text("شراء").font(.system(size: 12)); Num("\(pct(b))%", 14, .semibold, .up) }
                        Spacer()
                        Choice(items: [(1, "1"), (5, "5"), (15, "15"), (30, "30")], sel: $m.pressureWindow, size: 11)
                        Text("دقيقة").font(.system(size: 11)).foregroundStyle(Color.sub)
                        Spacer()
                        HStack(spacing: 5) { Num("\(100 - pct(b))%", 14, .semibold, .down); Text("بيع").font(.system(size: 12)) }
                    } else { Text("لا توجد صفقات كافية لحساب الضغط").font(.system(size: 12)).foregroundStyle(Color.sub); Spacer() }
                }
                GeometryReader { g in
                    let b = Double(pct(w?.buyShare ?? 0)) / 100
                    HStack(spacing: 2) {
                        if w?.buyShare != nil { Capsule().fill(Color.up).frame(width: max(0, (g.size.width - 2) * b)); Capsule().fill(Color.down) } else { Capsule().fill(Color.line) }
                    }.animation(.easeOut(duration: 0.2), value: b)
                }.frame(height: 8)
                HStack {
                    Text("نسبة الأحجام المنفذة بأوامر مهاجمة، وليست احتمال نجاح.").font(.system(size: 11)).foregroundStyle(Color.sub)
                    Spacer()
                    if let w, !w.complete, w.buyShare != nil { Text("النافذة غير مكتملة").font(.system(size: 11)).foregroundStyle(Color.sub) }
                }
            }.help(m.source(of: "ضغط \(m.pressureWindow) د"))
        }.card()
    }
}

struct ScenarioCard: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let c = s.scenario {
                HStack(spacing: 10) {
                    Text("سيناريو \(c.direction.nameAr)").font(.system(size: 18, weight: .semibold)).foregroundStyle(c.direction == .long ? Color.up : Color.down)
                    Text(c.strategy.nameAr).font(.system(size: 13)).foregroundStyle(Color.sub)
                    Spacer()
                    Text(c.status.nameAr).font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 4)
                        .foregroundStyle(c.status == .active ? Color.white : Color.ink).background(c.status == .active ? Color.ink : Color.line, in: Capsule())
                }
                HStack(alignment: .top, spacing: 0) {
                    cell("نطاق الدخول", "\(s.symbol.text(c.entryLow)) – \(s.symbol.text(c.entryHigh))")
                    cell("الإلغاء", s.symbol.text(c.invalidation))
                    ForEach(Array(c.targets.prefix(2).enumerated()), id: \.offset) { i, t in cell("الهدف \(i + 1)", s.symbol.text(t.price), t.basis) }
                }
                Text(c.statusNote ?? c.reason).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                if let e = m.out?.explanations[c.id], !e.isEmpty { Text("قراءة Claude: \(e)").font(.system(size: 12)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    if let l = key(c) { Text("أهم سيولة: \(ltr("\(l.size)")) عقد عند \(ltr(s.symbol.text(l.price)))") }
                    if let w = c.newsWarning { Text(w) }
                    Spacer()
                    Text("حُدّث \(ltr(Fmt.time(c.updatedAt)))")
                }.font(.system(size: 11)).foregroundStyle(Color.sub)
            } else {
                Text(s.quality.ok ? "لا يوجد سيناريو الآن" : m.closed != nil ? "لا سيناريوهات والسوق مغلق" : "لا سيناريوهات حتى تكتمل البيانات").font(.system(size: 18, weight: .semibold))
                Text(s.quality.ok ? "المراقبة مستمرة. يظهر السيناريو عند توافق عدة أدلة مستقلة." : "يستأنف التطبيق التحليل تلقائياً عند سلامة البيانات.").font(.system(size: 13)).foregroundStyle(Color.sub)
                Spacer(minLength: 0)
            }
        }.frame(minHeight: 150, alignment: .top).card()
    }
    /// Largest resting level on the side that supports the scenario.
    private func key(_ c: Scenario) -> LiquidityLevel? { (c.direction == .long ? s.buyLiquidity : s.sellLiquidity).max { $0.size < $1.size } }
    private func cell(_ t: String, _ v: String, _ note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t).font(.system(size: 11)).foregroundStyle(Color.sub)
            Num(v, 15, .medium)
            if let note { Text(note).font(.system(size: 10)).foregroundStyle(Color.sub).lineLimit(1) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LiquidityCard: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot
    var body: some View {
        let top = max(1, (s.sellLiquidity + s.buyLiquidity).map(\.size).max() ?? 1)
        VStack(alignment: .leading, spacing: 0) {
            Title(t: "السيولة المعلقة الظاهرة", note: "عقود").padding(.bottom, 10)
            if s.sellLiquidity.isEmpty && s.buyLiquidity.isEmpty {
                Text("عمق السوق غير متاح الآن").font(.system(size: 13)).foregroundStyle(Color.sub).frame(maxWidth: .infinity)
                Spacer(minLength: 10)
            } else {
                ForEach(s.sellLiquidity) { row($0, top) }
                HStack(spacing: 10) {
                    Rectangle().fill(Color.line).frame(height: 1)
                    Num(s.price.map(s.symbol.text) ?? "—", 17, .semibold).fixedSize()
                    Rectangle().fill(Color.line).frame(height: 1)
                }.padding(.vertical, 9)
                ForEach(s.buyLiquidity) { row($0, top) }
                Spacer(minLength: 0)
            }
        }.card()
    }
    private func row(_ l: LiquidityLevel, _ top: Int) -> some View {
        let c = l.side == .ask ? Color.down : Color.up
        return VStack(spacing: 5) {
            HStack {
                Num(s.symbol.text(l.price), 15, .medium).frame(width: 96, alignment: .leading)
                Num(signed(l.distance, s.symbol.decimals), 11, .regular, .sub)
                Spacer()
                Text(l.state.nameAr).font(.system(size: 11)).foregroundStyle(l.state == .pulling ? Color.down : Color.sub)
                Num("\(l.size)", 15, .semibold, c).frame(width: 52, alignment: .trailing)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) { Capsule().fill(Color.line.opacity(0.6)); Capsule().fill(c.opacity(0.75)).frame(width: g.size.width * CGFloat(l.size) / CGFloat(top)) }
            }.frame(height: 3)
        }.padding(.vertical, 8).help(m.source(of: "سيولة \(l.side == .ask ? "بيع" : "شراء") \(s.symbol.text(l.price))"))
    }
}

struct SessionsCard: View {
    var s: MarketSnapshot
    var rows: [SessionRange]? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Title(t: "الجلسات", note: "بتوقيت دبي")
            let r = rows ?? s.sessions
            if r.isEmpty { Text("لا توجد بيانات جلسات بعد").font(.system(size: 13)).foregroundStyle(Color.sub) }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                GridRow { h("الجلسة"); h("الوقت"); h("القمة"); h("حالتها"); h("القاع"); h("حالته") }
                ForEach(r) { x in
                    Divider().overlay(Color.line)
                    GridRow {
                        HStack(spacing: 6) { Text(x.nameAr).font(.system(size: 13, weight: x.active ? .semibold : .regular)); if !x.complete { Text("جزئي").font(.system(size: 10)).foregroundStyle(Color.sub).help("لم تتوفر البيانات من بداية الجلسة") } }
                        Num("\(Fmt.shortTime(x.start))–\(Fmt.shortTime(x.end))", 11, .regular, .sub)
                        Num(s.symbol.text(x.high), 13, .medium); st(x.highState)
                        Num(s.symbol.text(x.low), 13, .medium); st(x.lowState)
                    }
                }
            }
        }.card()
    }
    private func h(_ t: String) -> some View { Text(t).font(.system(size: 11)).foregroundStyle(Color.sub).frame(maxWidth: .infinity, alignment: .leading) }
    private func st(_ b: BreakState) -> some View { Text(b.nameAr).font(.system(size: 11)).foregroundStyle(b == .broken || b == .rejected ? Color.ink : Color.sub).lineLimit(1) }
}

struct TimersCard: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Title(t: "إغلاق الشمعة", note: "متزامن مع وقت البيانات")
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let n = nowNs() + s.clockOffset, live = m.closed == nil && s.quality.lastRecv > 0 && nowNs() - s.quality.lastRecv < 60 * nsPerSec
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 22), count: 2), spacing: 16) {
                    ForEach(CandleTimer.frames, id: \.seconds) { f in
                        let r = CandleTimer.remaining(f.seconds, exchangeNow: n)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(name(f.seconds)).font(.system(size: 11)).foregroundStyle(Color.sub)
                            Num(live ? CandleTimer.text(r) : "—", 18, .medium)
                            GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Color.line); if live { Capsule().fill(Color.ink.opacity(0.65)).frame(width: g.size.width * (1 - CGFloat(r) / CGFloat(f.seconds))) } } }.frame(height: 3)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }.card()
    }
    private func name(_ s: Int64) -> String { switch s { case 60: return "دقيقة"; case 120: return "دقيقتان"; case 300: return "5 دقائق"; case 900: return "15 دقيقة"; case 1800: return "30 دقيقة"; default: return "ساعة" } }
}
