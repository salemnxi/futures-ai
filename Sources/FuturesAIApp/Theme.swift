import SwiftUI
import SFCore

extension Color {
    init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
    static let bg = Color(hex: 0xF5F5F3), card = Color.white, ink = Color(hex: 0x1D1D1F), sub = Color(hex: 0x737670), line = Color(hex: 0xE8E8E4)
    static let up = Color(hex: 0x287653), down = Color(hex: 0xA74C49)
}
extension View {
    func themed() -> some View {
        environment(\.layoutDirection, .rightToLeft).environment(\.locale, Locale(identifier: "ar_AE@numbers=latn")).preferredColorScheme(.light).foregroundStyle(Color.ink).background(Color.bg).tint(Color.up)
    }
    func card(_ pad: CGFloat = 20) -> some View {
        padding(pad).frame(maxWidth: .infinity, alignment: .leading).background(Color.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.line))
    }
}
/// Isolates a value from the text around it: numbers and Latin read left to right, anything with Arabic reads right to left.
func ltr(_ s: String) -> String {
    let ar = s.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
    return "\(ar ? "\u{2067}" : "\u{2066}")\(s)\u{2069}"
}
func signed(_ v: Double, _ d: Int) -> String { ltr((v > 0 ? "+" : v < 0 ? "-" : "") + Fmt.number(abs(v), d)) }
func pct(_ v: Double) -> Int { Int((v * 100).rounded()) }

struct Num: View {
    var s: String, size: CGFloat = 13, weight: Font.Weight = .regular, color: Color = .ink
    init(_ s: String, _ size: CGFloat = 13, _ weight: Font.Weight = .regular, _ color: Color = .ink) { self.s = s; self.size = size; self.weight = weight; self.color = color }
    var body: some View { Text(ltr(s)).font(.system(size: size, weight: weight)).monospacedDigit().foregroundStyle(color).lineLimit(1) }
}
struct Title: View {
    var t: String, note: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(t).font(.system(size: 13, weight: .semibold))
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(Color.sub) }
        }
    }
}
/// Quiet segmented choice used for the instrument and the pressure window.
struct Choice<T: Hashable>: View {
    var items: [(T, String)]
    @Binding var sel: T
    var size: CGFloat = 12
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { v, l in
                Button { withAnimation(.easeOut(duration: 0.18)) { sel = v } } label: {
                    Text(ltr(l)).font(.system(size: size, weight: sel == v ? .semibold : .regular)).foregroundStyle(sel == v ? Color.ink : Color.sub)
                        .padding(.horizontal, size).padding(.vertical, size * 0.4)
                        .background(sel == v ? Color.card : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(sel == v ? .isSelected : [])
            }
        }.padding(3).background(Color.line.opacity(0.7), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
