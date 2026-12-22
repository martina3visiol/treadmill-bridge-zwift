// The workout screen: cards with a small profile, a big profile coloured by your pace zones, and the intervals as a table
// where repetitions are folded. Everything here takes plain blocks, so it can be drawn without a treadmill or a window.
import SwiftUI

func clockText(_ s: Double) -> String {
    let t = Int(s.rounded())
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

extension Block {
    var meters: Double { timed ? duration * (startSpeed + endSpeed) / 2 / 3600 * 1000 : distance }
    var isRamp: Bool { abs(startSpeed - endSpeed) >= 0.05 }
}

struct WorkoutStats {
    let time: Double, km: Double, count: Int, maxIncline: Double
    init(_ b: [Block]) {
        time = b.reduce(0) { $0 + $1.estimatedSeconds }; km = b.reduce(0) { $0 + $1.meters } / 1000
        count = b.count; maxIncline = b.map(\.incline).max() ?? 0
    }
}

/// The speed of every interval as a bar as wide as it lasts; a ramp is a slope that goes the way it is written.
struct ProfileChart: View {
    let blocks: [Block]
    var zones: ZoneScale = .current
    var highlight: Int? = nil      // the interval picked in the table: the others fade
    var hover: Int? = nil          // the interval under the pointer in the table
    var body: some View {
        Canvas { ctx, size in
            let total = max(1, blocks.reduce(0) { $0 + $1.estimatedSeconds })
            let vmax = max(1, (blocks.map { max($0.startSpeed, $0.endSpeed) }.max() ?? 1) * 1.12)
            let h = size.height
            var x: CGFloat = 0
            for (i, b) in blocks.enumerated() {
                let full = CGFloat(b.estimatedSeconds / total) * size.width
                let w = max(1, full - 1.5)
                let hl = CGFloat(b.startSpeed / vmax) * h, hr = CGFloat(b.endSpeed / vmax) * h
                var p = Path()
                if b.isRamp {
                    p.move(to: CGPoint(x: x, y: h)); p.addLine(to: CGPoint(x: x, y: h - hl))
                    p.addLine(to: CGPoint(x: x + w, y: h - hr)); p.addLine(to: CGPoint(x: x + w, y: h)); p.closeSubpath()
                } else {
                    p = Path(roundedRect: CGRect(x: x, y: h - hl, width: w, height: hl), cornerRadius: 2)
                }
                var layer = ctx
                if let h = highlight, h != i { layer.opacity = 0.35 }
                if zones.index(b.startSpeed) != zones.index(b.endSpeed) {
                    layer.fill(p, with: .linearGradient(Gradient(colors: [zones.color(b.startSpeed), zones.color(b.endSpeed)]),
                                                        startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + w, y: 0)))
                } else {
                    layer.fill(p, with: .color(zones.color((b.startSpeed + b.endSpeed) / 2)))
                }
                if highlight == i { ctx.stroke(p, with: .color(.white), lineWidth: 2.5) }
                else if hover == i { ctx.stroke(p, with: .color(.white.opacity(0.65)), lineWidth: 1.5) }
                x += full
            }
        }
    }
}

struct ZoneLegend: View {
    var zones: ZoneScale = .current
    var body: some View {
        HStack(spacing: 14) {
            ForEach(zones.names.indices, id: \.self) { i in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(ZoneScale.colors[min(i, ZoneScale.colors.count - 1)]).frame(width: 10, height: 10)
                    Text(zones.names[i]).font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }
}

struct WorkoutCard: View {
    let name: String
    let blocks: [Block]?
    let problem: String?
    let selected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.headline)
            if let b = blocks {
                let s = WorkoutStats(b)
                Text(String(format: "%d intervals · %@ · %.1f km", s.count, clockText(s.time), s.km) + (s.maxIncline > 0 ? String(format: " · up to %.0f%%", s.maxIncline) : ""))
                    .font(.caption).foregroundColor(.secondary)
                ProfileChart(blocks: b).frame(height: 44).padding(.top, 4)
            } else if let p = problem {
                Text(p).font(.caption).foregroundColor(.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(selected ? Color.green.opacity(0.10) : Color.black.opacity(0.25)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.green : Color.clear, lineWidth: 2))
        .contentShape(Rectangle())
    }
}

struct StatTile: View {
    let label: String, value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1).foregroundColor(.secondary)
            Text(value).font(.system(size: 20, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.25)))
    }
}

/// What the table shows: a repeated group is folded to its first repetition and one line that says how many are hidden;
/// opening it shows every interval with its own number.
private enum TableRow: Identifiable {
    case section(String)
    case group(id: Int, title: String, folded: Bool)
    case block(Int)
    case more(group: Int, reps: Int, from: Int, to: Int)
    var id: String {
        switch self {
        case .section(let s): return "s" + s
        case .group(let g, _, _): return "g\(g)"
        case .block(let i): return "b\(i)"
        case .more(let g, _, _, _): return "m\(g)"
        }
    }
}

private func tableRows(_ blocks: [Block], expanded: Set<Int>) -> [TableRow] {
    var lastOf: [Int: Int] = [:]
    for (i, b) in blocks.enumerated() where b.group >= 0 { lastOf[b.group] = i }
    var rows: [TableRow] = [], lastGroup = -2, lastSection = "", folded = false, moreAdded = false
    for (i, b) in blocks.enumerated() {
        let repeated = b.group >= 0 && b.reps > 1
        if b.group != lastGroup {
            lastGroup = b.group; moreAdded = false; folded = false
            if repeated {
                folded = !expanded.contains(b.group)
                rows.append(.group(id: b.group, title: (b.section.isEmpty ? "" : b.section + " · ") + "repeat \(b.reps) ×", folded: folded)); lastSection = b.section
            }
        }
        if b.section != lastSection { lastSection = b.section; if !b.section.isEmpty && !repeated { rows.append(.section(b.section)) } }
        if repeated, folded, b.rep > 1 {
            if !moreAdded { rows.append(.more(group: b.group, reps: b.reps - 1, from: i + 1, to: (lastOf[b.group] ?? i) + 1)); moreAdded = true }
            continue
        }
        rows.append(.block(i))
    }
    return rows
}

struct WorkoutTable: View {
    let blocks: [Block]
    let picked: Int?
    let hover: Int?
    let onPick: (Int) -> Void
    let onHover: (Int?) -> Void
    var expanded: Set<Int> = []
    var onToggle: (Int) -> Void = { _ in }
    var scrolls = true          // false only when it is drawn to an image (that cannot show a scrolling area)

    var body: some View {
        Group { if scrolls { ScrollView { content } } else { content } }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.25)))
    }

    private var content: some View {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                ForEach(tableRows(blocks, expanded: expanded)) { row in
                    switch row {
                    case .section(let s): Text(s).font(.caption.weight(.bold)).foregroundColor(.secondary).padding(.top, 8).padding(.horizontal, 10)
                    case .group(let id, let title, let folded):
                        HStack(spacing: 5) {
                            Image(systemName: folded ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .bold))
                            Text(title).font(.caption.weight(.bold))
                        }.foregroundColor(Color(red: 0.65, green: 0.64, blue: 1)).padding(.top, 8).padding(.horizontal, 10).contentShape(Rectangle()).onTapGesture { onToggle(id) }
                    case .more(let g, let n, let from, let to):
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            Text("\(n) more repetitions · intervals \(from)–\(to)").font(.caption)
                        }.foregroundColor(.secondary).padding(.vertical, 6).padding(.horizontal, 10).contentShape(Rectangle()).onTapGesture { onToggle(g) }
                    case .block(let i): blockRow(i)
                    }
                }
            }.padding(6)
    }

    private var header: some View {
        HStack(spacing: 8) {
            col("#", 26); col("LENGTH", 74); col("SPEED", 150); col("PACE", 132); col("INCLINE", 58); col("TIME", 52)
            Spacer(minLength: 0)
        }.font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary).padding(.horizontal, 10).padding(.vertical, 6)
    }
    private func col(_ t: String, _ w: CGFloat) -> some View { Text(t).frame(width: w, alignment: .leading) }

    private func blockRow(_ i: Int) -> some View {
        let b = blocks[i], selected = i == picked, hovered = hover == i
        let up = b.endSpeed > b.startSpeed
        let u = Units.current, other: Units = u == .km ? .mi : .km      // the unit chosen in Settings is the bold one, the other is the line below
        return HStack(spacing: 8) {
            Text("\(i + 1)").foregroundColor(.secondary).frame(width: 26, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                lengthMain(b, u)
                if let t = lengthSub(b, u) { Text(t).font(.caption).foregroundColor(.secondary) }
            }.frame(width: 74, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    if b.isRamp {
                        Text(String(format: "%.1f", u.speed(b.startSpeed))).bold()
                        Text(up ? "↗" : "↘").foregroundColor(up ? .green : .cyan)
                        Text(String(format: "%.1f", u.speed(b.endSpeed))).bold()
                    } else { Text(String(format: "%.1f", u.speed(b.startSpeed))).bold() }
                    Text(u.speedLabel).font(.caption).foregroundColor(.secondary)
                }
                Text(b.isRamp ? String(format: "%.1f %@ %.1f %@", other.speed(b.startSpeed), up ? "↗" : "↘", other.speed(b.endSpeed), other.speedLabel)
                              : String(format: "%.1f %@", other.speed(b.startSpeed), other.speedLabel)).font(.caption).foregroundColor(.secondary)
            }.frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(b.isRamp ? "\(clockText(u.paceSeconds(b.startSpeed))) → \(clockText(u.paceSeconds(b.endSpeed)))" : clockText(u.paceSeconds(b.startSpeed)))
                    Text(u.paceLabel).font(.caption).foregroundColor(.secondary)
                }
                Text((b.isRamp ? "\(clockText(other.paceSeconds(b.startSpeed))) → \(clockText(other.paceSeconds(b.endSpeed)))" : clockText(other.paceSeconds(b.startSpeed))) + " " + other.paceLabel)
                    .font(.caption).foregroundColor(.secondary)
            }.frame(width: 132, alignment: .leading)
            HStack(spacing: 3) { Text(String(format: "%.1f", b.incline)); Text("%").font(.caption).foregroundColor(.secondary) }.frame(width: 58, alignment: .leading)
            Text(clockText(b.estimatedSeconds)).frame(width: 52, alignment: .leading)
            Spacer(minLength: 0)
            if selected || hovered {
                Text(selected ? "From here" : "Start here").font(.caption.weight(.bold)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(selected ? Color.green : Color.gray.opacity(0.5))).foregroundColor(selected ? .black : .white)
            }
        }
        .font(.system(size: 14)).padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.green.opacity(0.16) : hovered ? Color.white.opacity(0.06) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.green : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { onPick(i) }
        .onHover { onHover($0 ? i : nil) }
    }

    private func lengthMain(_ b: Block, _ u: Units) -> Text {
        if b.timed { return Text(clockText(b.duration)).bold() }
        if u == .mi { return Text(String(format: "%.2f", b.distance / 1000 / Units.mile)).bold() + Text(" mi").font(.caption).foregroundColor(.secondary) }
        return lengthText(b).bold()
    }
    private func lengthSub(_ b: Block, _ u: Units) -> String? {
        if b.timed { return nil }
        if u == .mi { return b.distance >= 1000 ? String(format: "%.2f km", b.distance / 1000) : String(format: "%.0f m", b.distance) }
        return String(format: "%.2f mi", b.distance / 1000 / Units.mile)
    }
    private func lengthText(_ b: Block) -> Text {
        if b.timed { return Text(clockText(b.duration)) }
        return b.distance >= 1000 ? Text(String(format: "%.2f", b.distance / 1000)) + Text(" km").font(.caption).foregroundColor(.secondary)
                                  : Text(String(format: "%.0f", b.distance)) + Text(" m").font(.caption).foregroundColor(.secondary)
    }
}

struct WorkoutDetail: View {
    let name: String
    let blocks: [Block]
    let picked: Int?
    let hover: Int?
    let onPick: (Int) -> Void
    let onHover: (Int?) -> Void
    var scrolls = true
    var onEdit: (() -> Void)? = nil
    var trailing: AnyView? = nil       // next to the title, after Edit text (the Start button)
    var status: AnyView? = nil         // a line under the title
    var expanded: Set<Int> = []
    var onToggle: (Int) -> Void = { _ in }
    var body: some View {
        let s = WorkoutStats(blocks)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(name).font(.system(size: 26, weight: .bold, design: .rounded))
                Spacer()
                if let onEdit { Button { onEdit() } label: { ActionLabel(title: "Edit", icon: "pencil") }.buttonStyle(.bordered) }
                if let trailing { trailing }
            }
            if let status { status }
            HStack(spacing: 8) {
                StatTile(label: "Time", value: clockText(s.time)); StatTile(label: "Distance", value: String(format: "%.2f km", s.km))
                StatTile(label: "Intervals", value: "\(s.count)"); StatTile(label: "Max incline", value: String(format: "%.0f %%", s.maxIncline))
            }
            VStack(alignment: .leading, spacing: 6) {
                ProfileChart(blocks: blocks, highlight: picked, hover: hover).frame(height: 120)
                HStack { ZoneLegend(); Spacer(); Text("0:00 → \(clockText(s.time))").font(.caption).foregroundColor(.secondary) }
            }.padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.25)))
            WorkoutTable(blocks: blocks, picked: picked, hover: hover, onPick: onPick, onHover: onHover, expanded: expanded, onToggle: onToggle, scrolls: scrolls)
        }
    }
}


/// The label of the two buttons beside the workout title: Edit and Start have exactly the same size.
struct ActionLabel: View {
    let title: String, icon: String
    var body: some View { Label(title, systemImage: icon).font(.system(size: 16, weight: .semibold)).frame(width: 100, height: 30) }
}
