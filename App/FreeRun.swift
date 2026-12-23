// Free run: the app only reads the treadmill and records the activity. It never sends a command to the belt.
// The activity starts when the belt first moves; the clock counts only while it moves. Ending it writes the FIT file.
import Foundation
import SwiftUI

final class FreeRun: ObservableObject {
    @Published private(set) var active = false { didSet { if oldValue != active { onActiveChange?() } } }
    @Published private(set) var ended = false                // the activity is closed, the summary is shown
    @Published private(set) var started = false              // the belt has moved: the recording is running
    @Published private(set) var dataLost = false
    @Published private(set) var distance = 0.0               // metres
    @Published private(set) var elapsed = 0.0                // seconds with the belt moving
    @Published private(set) var speed = 0.0                  // km/h
    @Published private(set) var incline = 0.0                // %
    @Published private(set) var heartRate = 0
    @Published private(set) var fitFile: URL?

    // The average counts from the last reset (or from the start); the totals above never reset.
    @Published private(set) var avgSince: Date?              // when the average was last reset, nil = from the start
    @Published private(set) var undoUntil: Date?             // for 3 s after a reset the click can be undone
    private var avgDistance = 0.0, avgElapsed = 0.0
    private var pending: (distance: Double, elapsed: Double, since: Date?, at: Date, lapDistance: Double)?
    var totalAvgSpeed: Double { elapsed > 0 ? distance / 1000 / (elapsed / 3600) : 0 }      // the whole activity, for the summary
    var avgSpeed: Double { avgElapsed > 0 ? avgDistance / 1000 / (avgElapsed / 3600) : 0 }

    /// Zeroes the average. A lap is written to the FIT file when the 3 s to undo are over.
    func resetAverage(now: Date = Date()) {
        guard active, !ended, started else { return }
        commitReset()      // a second click inside the 3 s keeps the first one
        pending = (avgDistance, avgElapsed, avgSince, now, distance)
        avgDistance = 0; avgElapsed = 0; avgSince = now
        undoUntil = now.addingTimeInterval(3)
        note("Average reset")
    }
    func undoReset() {
        guard let p = pending else { return }
        avgDistance = p.distance; avgElapsed = p.elapsed; avgSince = p.since
        pending = nil; undoUntil = nil
        note("Average restored")
    }
    private func commitReset() {
        if let p = pending { recorder.lap(now: p.at, distance: p.lapDistance) }
        pending = nil; undoUntil = nil
    }

    // Wired by the runner: how to tell the log and how to bring the data back.
    var onActiveChange: (() -> Void)?
    var note: (String) -> Void = { _ in }
    var resubscribe: () -> Void = {}
    var reconnect: () -> Void = {}

    private let recorder = FitRecorder()
    private var lastTick: Date?, lastSample = Date(), lastRecover: Date?
    private var timer: Timer?

    func begin(now: Date = Date()) {
        guard !active else { return }
        avgDistance = 0; avgElapsed = 0; avgSince = nil; undoUntil = nil; pending = nil
        started = false; ended = false; dataLost = false; distance = 0; elapsed = 0; speed = 0; incline = 0; heartRate = 0; fitFile = nil
        lastTick = nil; lastSample = now; lastRecover = nil
        active = true
        note("Free run: the app only reads the treadmill, it sends nothing")
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.second() }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    /// Closes the recording (the belt is left as it is).
    func end(now: Date = Date()) {
        guard active, !ended else { return }
        timer?.invalidate(); timer = nil
        commitReset()
        if started { recorder.finish(now: now, distance: distance); fitFile = recorder.url }
        ended = true
        note(started ? "Free run ended: " + String(format: "%.2f km in %d:%02d", distance / 1000, Int(elapsed) / 60, Int(elapsed) % 60) : "Free run ended before the belt moved")
    }
    /// Leaves the summary.
    func close() { guard ended else { return }; active = false; ended = false }

    /// Every treadmill packet.
    func tick(_ r: Reading, _ now: Date) {
        guard active, !ended else { return }
        lastSample = now
        if dataLost { dataLost = false; note("Treadmill data is back") }
        speed = r.speed; incline = r.incline; heartRate = r.heartRate
        let dt = min(2, max(0, now.timeIntervalSince(lastTick ?? now))); lastTick = now
        if r.speed > 0 {
            if !started { started = true; recorder.begin(name: "Free run", at: now); fitFile = recorder.url; note("The belt moves: the activity starts") }
            distance += r.speed / 3.6 * dt; elapsed += dt
            avgDistance += r.speed / 3.6 * dt; avgElapsed += dt
        }
        if started { recorder.add(now: now, distance: distance, speed: r.speed, incline: r.incline, heartRate: r.heartRate) }
    }

    /// Once a second: no data is never a reason to end the activity. Warn, carry the numbers on and reconnect.
    private func second() {
        guard active, !ended else { return }
        if let u = undoUntil, Date() >= u { commitReset() }
        let gap = Date().timeIntervalSince(lastSample)
        if gap > 4, !dataLost {
            dataLost = true; lastRecover = nil
            note("No treadmill data for 4 s: the belt is NOT stopped, the activity clock keeps going")
            resubscribe()
        }
        if dataLost {
            if started, speed > 0 { distance += speed / 3.6; elapsed += 1; avgDistance += speed / 3.6; avgElapsed += 1 }      // carried on with the last known speed
            if gap > 8, lastRecover == nil || Date().timeIntervalSince(lastRecover!) > 30 {
                lastRecover = Date(); note("Reconnecting to the treadmill (letting it go for 10 s first)…"); reconnect()
            }
        }
    }
}

// MARK: screen

private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }

struct FreeRunView: View {
    @ObservedObject var free: FreeRun
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if free.ended { summary } else { live }
        }
    }

    private var live: some View {
        let u = Units.current
        let moving = free.speed >= 0.5
        return VStack(spacing: 6) {
            HStack {
                Text("Free run").font(.headline)
                Text("Read-only · the app sends nothing").font(.caption).foregroundColor(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 2).background(Capsule().fill(Color.gray.opacity(0.18)))
                Spacer()
            }
            GeometryReader { g in
                let gap: CGFloat = 16
                let h = g.size.height - 2 * gap
                VStack(spacing: gap) {
                    HStack(spacing: 6) {
                        FRCell(label: "DISTANCE", value: String(format: "%.2f", u.distance(free.distance / 1000)), unit: u.distanceLabel)
                        FRCell(label: "TIME", value: clock(Int(free.elapsed)), unit: "")
                        avgCell(u)
                    }.frame(height: h * 0.25)
                    center(moving: moving, u: u).frame(height: h * 0.50)
                    HStack(spacing: 6) {
                        FRCell(label: "INCLINE", value: String(format: "%.1f", free.incline), unit: "%")
                        FRCell(label: "SPEED", value: String(format: "%.1f", u.speed(free.speed)), unit: u.speedLabel)
                        FRCell(label: "HEART RATE", value: free.heartRate > 0 ? "\(free.heartRate)" : "—", unit: free.heartRate > 0 ? "bpm" : "")
                    }.frame(height: h * 0.25)
                }
            }
            Button { free.end() } label: { Text("END ACTIVITY").font(.title.bold()).frame(maxWidth: .infinity, minHeight: 54) }
                .buttonStyle(.borderedProminent).tint(free.speed > 0 ? .gray : .red)          // red only while the belt is at rest
            Text("Ending the activity does not touch the belt: use the console to stop it.").font(.caption).foregroundColor(.secondary)
        }
    }

    /// The average: a click zeroes it. For 3 s afterwards the cell offers to undo.
    private func avgCell(_ u: Units) -> some View {
        let since: String = free.avgSince.map { d in let f = DateFormatter(); f.dateFormat = "HH:mm"; return " · from " + f.string(from: d) } ?? ""
        return ZStack {
            Button { free.resetAverage() } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Text("AVG PACE" + since).font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                        Text(u.paceLabel).font(.caption2).foregroundColor(.secondary)
                        Spacer(minLength: 0)
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.counterclockwise")
                            Text("RESET")
                        }
                        .font(.caption2.weight(.bold)).foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color.white.opacity(0.18)))
                    }
                    SegmentDisplay(text: free.avgSpeed >= 0.5 ? clock(Int(u.paceSeconds(free.avgSpeed).rounded())) : "—", color: .white).padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
                .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain).disabled(!free.started)
            .help("Click to zero the average (the totals stay)")
            if free.undoUntil != nil {
                HStack(spacing: 10) {
                    Text("Average reset").font(.callout.weight(.semibold))
                    Button("Undo") { free.undoReset() }.buttonStyle(.borderedProminent).tint(.orange)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.85)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange, lineWidth: 2))
            }
        }
    }

    @ViewBuilder private func center(moving: Bool, u: Units) -> some View {
        if free.dataLost {
            let on = Int(Date().timeIntervalSinceReferenceDate * 2) % 2 == 0
            VStack(spacing: 4) {
                Text("NO TREADMILL DATA · reconnecting…").font(.callout.weight(.semibold)).foregroundColor(.orange)
                Text("NO DATA").font(.system(size: 110, weight: .black, design: .rounded)).minimumScaleFactor(0.2).lineLimit(1).foregroundColor(on ? .orange : .orange.opacity(0.25))
                Text("The belt keeps going and the activity clock too. Use the console to stop it.").font(.callout).foregroundColor(.secondary)
            }
            .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(on ? 0.22 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange, lineWidth: 2))
        } else if !free.started {
            VStack(spacing: 6) {
                Text("PACE").font(.caption).foregroundColor(.secondary)
                Text("Start the belt").font(.system(size: 64, weight: .bold, design: .rounded)).minimumScaleFactor(0.3).lineLimit(1).foregroundColor(.secondary)
                Text("The activity begins when the belt moves").font(.callout).foregroundColor(.secondary)
            }
            .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.gray.opacity(0.5), lineWidth: 2))
        } else {
            VStack(spacing: 0) {
                Text("PACE").font(.caption).foregroundColor(.secondary)
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    SegmentDisplay(text: moving ? clock(Int(u.paceSeconds(free.speed).rounded())) : "—", color: .white)
                    Text(u.paceLabel).font(.title3).foregroundColor(.secondary)
                }.padding(.vertical, 8)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.green, lineWidth: 2))
        }
    }

    private var summary: some View {
        let u = Units.current
        return VStack(alignment: .leading, spacing: 10) {
            Text("Free run").font(.headline)
            if free.started {
                Label("Activity saved", systemImage: "checkmark.circle.fill").foregroundColor(.green).font(.title3)
                Text(String(format: "%.2f %@ in %@ · average pace %@ %@", u.distance(free.distance / 1000), u.distanceLabel, clock(Int(free.elapsed)),
                            free.totalAvgSpeed >= 0.5 ? clock(Int(u.paceSeconds(free.totalAvgSpeed).rounded())) : "—", u.paceLabel)).font(.callout)
                if let f = free.fitFile {
                    HStack {
                        Label("FIT saved: " + f.lastPathComponent, systemImage: "doc.fill").font(.callout).foregroundColor(.secondary)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.controlSize(.small)
                    }
                }
            } else {
                Label("The belt never moved: nothing was recorded.", systemImage: "info.circle").foregroundColor(.secondary).font(.title3)
            }
            Button("Back to workouts") { onClose() }
        }
    }
}

/// One value of the free run screen: label and unit above, the seven-segment number below (like the workout screen).
private struct FRCell: View {
    let label: String, value: String, unit: String
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(label).font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                if !unit.isEmpty { Text(unit).font(.caption2).foregroundColor(.secondary) }
                Spacer(minLength: 0)
            }
            SegmentDisplay(text: value, color: .white).padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
    }
}
