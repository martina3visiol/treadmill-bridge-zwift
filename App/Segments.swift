// Seven-segment numbers with the DSEG font (SIL Open Font License, see Fonts/DSEG-LICENSE.txt).
// The unlit segments are drawn faintly behind, like on a real display.
import SwiftUI
import CoreText

struct SegmentDisplay: View {
    static let fontName = "DSEG7Classic-BoldItalic"
    let text: String
    var color: Color = .white

    /// Makes the bundled font available to the app. Call once at launch.
    static func register(from url: URL? = Bundle.main.url(forResource: "DSEG7Classic-BoldItalic", withExtension: "ttf")) {
        if let url { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
    }

    private var ghost: String { String(text.map { $0.isNumber || $0 == "-" ? "8" : $0 }) }

    var body: some View { plain }

    private var plain: some View {
        GeometryReader { g in
            let size = g.size.height / 0.80          // a digit is about 0.8 of the font size tall
            ZStack {
                Text(ghost).font(.custom(Self.fontName, size: size)).foregroundColor(color.opacity(0.04))
                Text(text).font(.custom(Self.fontName, size: size)).foregroundColor(color)
            }
            .lineLimit(1).minimumScaleFactor(0.05)
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// Two numbers side by side in different colours, e.g. the interval number in red and the interval count in white.
struct SegmentPair: View {
    let first: String, second: String
    var firstColor: Color = .red, secondColor: Color = .white
    var body: some View {
        GeometryReader { g in
            let gap = g.size.height * 0.30
            let room = max(1, g.size.width - gap)
            let total = CGFloat(max(1, first.count + second.count))
            HStack(spacing: gap) {
                SegmentDisplay(text: first, color: firstColor).frame(width: room * CGFloat(first.count) / total)
                SegmentDisplay(text: second, color: secondColor).frame(width: room * CGFloat(second.count) / total)
            }.frame(width: g.size.width, height: g.size.height)
        }
    }
}


/// The progress of the workout as a row of slanted segments, like the unlit and lit bars of a seven-segment display.
struct SegmentBar: View {
    var fraction: Double
    var body: some View {
        GeometryReader { g in
            let h = g.size.height, slant = h * 0.18, gap: CGFloat = 4
            let n = max(10, Int((g.size.width - slant) / 18))
            let lit = Int((min(1, max(0, fraction)) * Double(n)).rounded())
            HStack(spacing: gap) {
                ForEach(0..<n, id: \.self) { i in SegmentShape(slant: slant).fill(Color.green.opacity(i < lit ? 1 : 0.07)) }
            }.padding(.trailing, slant)
        }.frame(height: 20)
    }
}

private struct SegmentShape: Shape {
    var slant: CGFloat
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * w + slant * (1 - y), y: r.minY + y * h) }
        var p = Path()
        p.move(to: P(0, 0.5)); p.addLine(to: P(0.09, 0)); p.addLine(to: P(0.91, 0)); p.addLine(to: P(1, 0.5))
        p.addLine(to: P(0.91, 1)); p.addLine(to: P(0.09, 1)); p.closeSubpath()
        return p
    }
}
