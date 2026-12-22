// The last 5 seconds of an interval: what to set for the next one, as big as the cell allows, with the countdown small and faint.
import SwiftUI

struct NextPreviewData {
    let number: Int, total: Int
    let speed: String, speedNote: String?, incline: String
    let length: String, time: String, pace: String
    var speedUnit = "km/h", paceUnit = "/km"
}

struct NextPreviewCell: View {
    let p: NextPreviewData
    let countdown: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let blink = Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            GeometryReader { g in
                let h = g.size.height
                VStack(spacing: 0) {
                    Text("NEXT · INTERVAL \(p.number) OF \(p.total)").font(.system(size: max(12, h * 0.085), weight: .heavy, design: .rounded)).foregroundColor(.orange)
                        .frame(height: h * 0.12)
                    HStack(spacing: 24) {
                        value(p.speed, unit: p.speedUnit + (p.speedNote.map { "  " + $0 } ?? ""), h: h)
                        value(p.incline, unit: "% incline", h: h)
                    }.frame(height: h * 0.52)
                    SegmentDisplay(text: countdown, color: Color.red.opacity(blink ? 0.34 : 0.10)).frame(height: h * 0.14).frame(maxWidth: .infinity)
                    Spacer(minLength: 0)
                    HStack { fact("LENGTH", p.length, h: h); fact("TIME", p.time, h: h); fact("PACE " + p.paceUnit.uppercased(), p.pace, h: h) }.frame(height: h * 0.18)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red, lineWidth: 2))
        }
    }
    private func value(_ v: String, unit: String, h: CGFloat) -> some View {
        VStack(spacing: 2) {
            SegmentDisplay(text: v, color: .white).frame(maxHeight: .infinity)
            Text(unit).font(.system(size: max(11, h * 0.065))).foregroundColor(.secondary)
        }.frame(maxWidth: .infinity)
    }
    private func fact(_ label: String, _ value: String, h: CGFloat) -> some View {
        VStack(spacing: 1) {
            Text(label).font(.system(size: max(9, h * 0.045), weight: .semibold)).foregroundColor(.secondary)
            Text(value).font(.system(size: max(14, h * 0.095), weight: .bold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
        }.frame(maxWidth: .infinity)
    }
}
