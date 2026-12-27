import AppKit
import Combine
import SwiftUI
import SFCore

/// One quiet line: the next important release, then the latest headlines, one at a time.
struct NewsStrip: View {
    @Environment(AppModel.self) private var m
    @State private var i = 0
    private let turn = Timer.publish(every: 8, on: .main, in: .common).autoconnect()
    var body: some View {
        let head = m.headlines, x = head.isEmpty ? nil : head[i % head.count]
        HStack(spacing: 14) {
            if let e = m.upcoming.first(where: { $0.impact == 1 }) {
                TimelineView(.periodic(from: .now, by: e.time - nowNs() < 7200 * nsPerSec ? 1 : 30)) { _ in
                    HStack(spacing: 8) {
                        Text(ltr(e.title)).font(.system(size: 12, weight: .semibold))
                        Text(until(e.time)).font(.system(size: 12)).monospacedDigit().foregroundStyle(e.time - nowNs() < 3600 * nsPerSec ? Color.down : Color.sub)
                    }
                }.fixedSize()
                Rectangle().fill(Color.line).frame(width: 1, height: 16)
            }
            if let x {
                Button { if let u = x.url.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) } } label: {
                    HStack(spacing: 8) {
                        Text(ltr("\(x.source)، \(when(x.time))")).font(.system(size: 11)).foregroundStyle(Color.sub).fixedSize()
                        Text(ltr(x.title)).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(x.title).id(x.id).transition(.opacity)
            } else {
                Text(m.out?.newsState.detail ?? "لا توجد عناوين حديثة").font(.system(size: 12)).foregroundStyle(Color.sub); Spacer(minLength: 0)
            }
        }.padding(.horizontal, 16).frame(height: 38).background(Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.line))
            .onReceive(turn) { _ in if head.count > 1 { withAnimation(.easeInOut(duration: 0.4)) { i = (i + 1) % head.count } } }
    }
}
/// "بعد 3 أيام", then hours and minutes, then a countdown in the last hour.
func until(_ t: Int64) -> String {
    let s = max(0, (t - nowNs()) / nsPerSec)
    if s >= 2 * 86400 { let d = s / 86400; return "بعد \(ltr("\(d)")) \(d == 2 ? "يومين" : d <= 10 ? "أيام" : "يوماً")".replacingOccurrences(of: "\(ltr("2")) يومين", with: "يومين") }
    if s >= 3600 { return "بعد \(ltr(String(format: "%d:%02d", s / 3600, s / 60 % 60))) ساعة" }
    return "بعد \(ltr(String(format: "%02d:%02d", s / 60, s % 60))) دقيقة"
}
func when(_ t: Int64) -> String { nowNs() - t < 20 * 3600 * nsPerSec ? Fmt.shortTime(t) : Fmt.arabicDay(t) }

struct CalendarCard: View {
    @Environment(AppModel.self) private var m
    var count = 5
    var body: some View {
        let e = Array(m.upcoming.prefix(count))
        VStack(alignment: .leading, spacing: 10) {
            Title(t: "تقويم الأخبار المؤثرة", note: "بتوقيت دبي")
            if e.isEmpty { Text("لا توجد مواعيد متاحة").font(.system(size: 13)).foregroundStyle(Color.sub) }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                ForEach(e) { x in
                    if x.id != e.first?.id { Divider().overlay(Color.line) }
                    GridRow {
                        Text(ltr(Fmt.arabicDay(x.time))).font(.system(size: 12)).foregroundStyle(Color.sub).fixedSize()
                        Num(Fmt.shortTime(x.time), 13, .medium).fixedSize()
                        HStack(spacing: 7) {
                            Text(ltr(x.title)).font(.system(size: 13, weight: x.impact == 1 ? .semibold : .regular)).lineLimit(1)
                            if x.impact == 1 { Text("تأثير عالٍ").font(.system(size: 10)).foregroundStyle(Color.down) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if let f = x.forecast { Text("المتوقع \(ltr(f))").font(.system(size: 11)).foregroundStyle(Color.sub).fixedSize() }
                        else { TimelineView(.periodic(from: .now, by: x.time - nowNs() < 7200 * nsPerSec ? 1 : 30)) { _ in Text(until(x.time)).font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.sub).fixedSize() } }
                    }.help("المصدر: \(x.source)")
                }
            }
            Spacer(minLength: 0)
        }.card()
    }
}

/// Resting buy orders against resting sell orders. The bar in the price card is the other measure: executed volume.
struct GaugeCard: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot?
    var fill = false
    var body: some View {
        let b = s?.bookPressure, share = b.map { Double(pct($0.buyShare)) / 100 }
        VStack(alignment: .leading, spacing: 8) {
            Title(t: "عداد ضغط السيولة", note: "أوامر معلقة")
            HStack(alignment: .bottom, spacing: 0) {
                side("شراء", b.map { $0.bid }, .up); Spacer(minLength: 4)
                ZStack(alignment: .bottom) {
                    Dial(share: share).frame(width: 150, height: 80).animation(.easeOut(duration: 0.3), value: share)
                    if let share { Num("\(pct(max(share, 1 - share)))%", 19, .semibold, share >= 0.5 ? .up : .down) } else { Num("—", 19, .medium, .sub) }
                }
                Spacer(minLength: 4); side("بيع", b.map { $0.ask }, .down)
            }
            Text(text(b)).font(.system(size: 11)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
            if fill { Spacer(minLength: 0) }
        }.card().help(m.source(of: "ضغط السيولة"))
    }
    private func text(_ b: BookPressure?) -> String {
        guard let b, let s else { return "يحتاج عمق السوق من مصدر مدفوع. لا يوجد رقم تقديري." }
        var t = "ضمن \(ltr(s.symbol.text(b.range))) من السعر. أوامر قد تُسحب، وليست احتمال نجاح."
        if let o = b.before { let d = pct(b.buyShare) - pct(o); if abs(d) >= 5 { t = "تحوّل نحو \(d > 0 ? "الشراء" : "البيع") خلال دقيقة. " + t } }
        return t
    }
    private func side(_ t: String, _ v: Int?, _ c: Color) -> some View {
        VStack(spacing: 2) { Num(v.map { "\($0)" } ?? "—", 16, .semibold, v == nil ? .sub : c); Text("\(t)").font(.system(size: 11)).foregroundStyle(Color.sub) }.frame(width: 72)
    }
}
/// Half circle, buyers on the right as in the rest of the right to left screen.
struct Dial: View, Animatable {
    var share: Double?
    var animatableData: Double { get { share ?? 0.5 } set { if share != nil { share = newValue } } }
    var body: some View {
        Canvas { c, z in
            let o = CGPoint(x: z.width / 2, y: z.height - 4), r = min(z.width / 2, z.height) - 8
            func arc(_ a: Double, _ b: Double, _ k: Color) { var p = Path(); p.addArc(center: o, radius: r, startAngle: .degrees(a), endAngle: .degrees(b), clockwise: false); c.stroke(p, with: .color(k), style: StrokeStyle(lineWidth: 7, lineCap: .butt)) }
            guard let share else { arc(180, 360, .line); return }
            // Angle 360 is the right end. Buyers fill from the right for their share.
            let m = 360 - 180 * share
            arc(180, max(180, m - 1), .down); arc(min(360, m + 1), 360, .up)
            let a = m * .pi / 180
            var n = Path(); n.move(to: CGPoint(x: o.x + (r - 13) * cos(a), y: o.y + (r - 13) * sin(a))); n.addLine(to: CGPoint(x: o.x + (r + 6) * cos(a), y: o.y + (r + 6) * sin(a)))
            c.stroke(n, with: .color(.ink), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }.environment(\.layoutDirection, .leftToRight).accessibilityHidden(true)
    }
}

/// Free mode: a reference price that is clearly not the futures contract, and nothing derived from it.
struct FreeCard: View {
    @Environment(AppModel.self) private var m
    var body: some View {
        let q = m.out?.free[m.symbol], err = m.out?.freeErrors[m.symbol]
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(q.map { ltr($0.instrument) } ?? m.symbol.nameAr).font(.system(size: 13)).foregroundStyle(Color.sub)
                    Num(q.map { Fmt.number($0.price, 2) } ?? "—", 46, .semibold, old(q) ? .sub : .ink)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    if let c = q?.changePct { Num((c > 0 ? "+" : c < 0 ? "-" : "") + Fmt.number(abs(c), 2) + "%", 18, .medium, c >= 0 ? .up : .down); Text("مقارنة مع الإغلاق السابق").font(.system(size: 11)).foregroundStyle(Color.sub) }
                    Text("سعر مرجعي مجاني").font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 4).background(Color.line, in: Capsule())
                }
            }
            if let q { Text("هذا ليس سعر عقد \(ltr(m.symbol.rawValue)). المصدر \(ltr(q.source))، آخر تحديث من المصدر \(ltr(Fmt.dateTime(q.sourceTime))) بتوقيت دبي.").font(.system(size: 12)) }
            if let err { Text(ltr(err)).font(.system(size: 12)).foregroundStyle(Color.down) }
            Rectangle().fill(Color.line).frame(height: 1)
            Text("السيناريوهات والسيولة والجلسات تحتاج سعر العقد نفسه وعمق السوق من مصدر مدفوع، ولذلك هي متوقفة.").font(.system(size: 13)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                SettingsLink { Text("تغيير المصدر").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 7).background(Color.ink, in: Capsule()) }.buttonStyle(.plain)
                Button { m.simulate(true) } label: { Text("تجربة بأسعار وهمية").font(.system(size: 12)).foregroundStyle(Color.sub) }.buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }.card()
    }
    private func old(_ q: FreeQuote?) -> Bool { guard let q else { return true }; return nowNs() - q.sourceTime > (m.symbol == .GC ? 120 : 300) * nsPerSec }
}
