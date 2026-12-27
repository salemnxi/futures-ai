import SwiftUI
import SFCore

/// Where the app would look for a buy and for a sell. Numbers come from computed levels; confirmation comes only from a scenario.
struct ZonesCard: View {
    @Environment(AppModel.self) private var m
    var s: MarketSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title(t: "مناطق الدخول المحتملة", note: m.isDemo ? "محسوبة من أسعار وهمية" : nil)
            if let b = s.zones.blocked {
                Text(m.closed != nil ? "لا مناطق والسوق مغلق" : "لا مناطق الآن").font(.system(size: 17, weight: .semibold))
                if m.closed == nil { Text("السبب: \(b)").font(.system(size: 13)).foregroundStyle(Color.sub) }
            } else {
                HStack(alignment: .top, spacing: 20) {
                    side(s.zones.buy, .long); Rectangle().fill(Color.line).frame(width: 1); side(s.zones.sell, .short)
                }.fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Text("حساب آلي لم يُختبر على بيانات حقيقية، وليس نصيحة استثمارية. انتظر التأكيد.").font(.system(size: 11)).foregroundStyle(Color.sub)
        }.card()
    }
    @ViewBuilder private func side(_ z: EntryZone?, _ d: Direction) -> some View {
        let c = d == .long ? Color.up : Color.down
        VStack(alignment: .leading, spacing: 9) {
            HStack { Text(d == .long ? "منطقة شراء" : "منطقة بيع").font(.system(size: 13, weight: .semibold)).foregroundStyle(c); Spacer(); if let z, z.distance != 0 { Num(signed(z.distance, s.symbol.decimals), 11, .regular, .sub).help("المسافة من السعر الحالي") } }
            if let z {
                Num("\(s.symbol.text(z.low)) – \(s.symbol.text(z.high))", 19, .semibold).minimumScaleFactor(0.8)
                Text(z.state.nameAr).font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 3)
                    .foregroundStyle(z.state == .confirmed ? Color.white : Color.ink).background(z.state == .confirmed ? c : Color.line, in: Capsule())
                row("الإلغاء", s.symbol.text(z.invalidation), nil)
                ForEach(Array(z.targets.enumerated()), id: \.offset) { i, t in row("الهدف \(i + 1)", s.symbol.text(t.price), t.basis) }
                Text(z.reason + (z.againstTrend ? " عكس اتجاه الساعة." : "")).font(.system(size: 12)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("لا توجد منطقة واضحة الآن").font(.system(size: 13)).foregroundStyle(Color.sub)
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading).help(m.source(of: "منطقة \(d == .long ? "شراء" : "بيع")"))
    }
    private func row(_ t: String, _ v: String, _ note: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(t).font(.system(size: 11)).foregroundStyle(Color.sub).frame(width: 46, alignment: .leading); Num(v, 14, .medium)
            if let note { Text(ltr(note)).font(.system(size: 10)).foregroundStyle(Color.sub).lineLimit(1) }
        }
    }
}
/// Free mode has no zones. It may show where the last finished day turned, which is a fact and not an entry.
struct FreeLevelsCard: View {
    @Environment(AppModel.self) private var m
    var body: some View {
        let l = m.out?.freeLevels[m.symbol]
        VStack(alignment: .leading, spacing: 12) {
            Title(t: "مناطق الدخول المحتملة")
            Text("لا يصدرها المصدر المجاني، لأنها تحتاج صفقات عقد \(ltr(m.symbol.rawValue)) وعمق السوق.").font(.system(size: 13))
            Rectangle().fill(Color.line).frame(height: 1)
            if let l {
                HStack(alignment: .top) {
                    cell("أعلى سعر", l.high); cell("الإغلاق", l.close); cell("أدنى سعر", l.low)
                }
                Text("مستويات مرجعية من آخر يوم مكتمل، \(ltr(l.day)). المصدر \(ltr(l.source)). هذه مستويات \(m.symbol == .GC ? "الأونصة الفورية" : "صندوق \(ltr("QQQ"))") وليست مناطق دخول.").font(.system(size: 11)).foregroundStyle(Color.sub)
            } else {
                Text("لعرض أعلى وأدنى سعر لليوم السابق، أضف مفتاح \(ltr(m.symbol == .GC ? "gold-api.com" : "Twelve Data")) المجاني من الإعدادات.").font(.system(size: 12)).foregroundStyle(Color.sub)
            }
        }.card()
    }
    private func cell(_ t: String, _ v: Double) -> some View { VStack(alignment: .leading, spacing: 3) { Text(t).font(.system(size: 11)).foregroundStyle(Color.sub); Num(Fmt.number(v, 2), 17, .medium) }.frame(maxWidth: .infinity, alignment: .leading) }
}
