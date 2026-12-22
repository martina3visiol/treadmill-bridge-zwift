// Keeps what the treadmill actually did (speed, incline, heart rate, distance) and writes it as a FIT file,
// so the activity survives if Zwift fails. The file is rewritten every 30 s while running and once more at the end.
import Foundation
import AppKit

final class FitRecorder {
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Treadmill Bridge", isDirectory: true)
    /// Creates the folder at launch, so a possible macOS permission question comes then and not during a run.
    static func prepare() { DispatchQueue.global(qos: .utility).async { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } }

    private(set) var url: URL?
    private var samples: [FitSample] = [], laps: [FitLap] = []
    private var start = Date(), lapStart = Date(), lapStartDistance = 0.0
    private var lastRecord = Date.distantPast, lastWrite = Date()
    private var finished = false
    private let queue = DispatchQueue(label: "fit-writer", qos: .utility)

    var started: Bool { url != nil && !finished }

    func begin(name: String, at now: Date) {
        samples = []; laps = []; start = now; lapStart = now; lapStartDistance = 0; lastRecord = .distantPast; lastWrite = now; finished = false
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmm"; f.locale = Locale(identifier: "en_US_POSIX")
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        url = Self.folder.appendingPathComponent("\(f.string(from: now)) \(safe).fit")
    }
    /// At most one record per second.
    func add(now: Date, distance: Double, speed: Double, incline: Double, heartRate: Int) {
        guard started, now.timeIntervalSince(lastRecord) >= 1 else { return }
        lastRecord = now
        samples.append(FitSample(time: now, distance: distance, speed: speed, incline: incline, heartRate: heartRate))
        if now.timeIntervalSince(lastWrite) >= 30 { lastWrite = now; write(end: now) }
    }
    func lap(now: Date, distance: Double) {
        guard started else { return }
        laps.append(FitLap(start: lapStart, end: now, startDistance: lapStartDistance, endDistance: distance))
        lapStart = now; lapStartDistance = distance
    }
    func finish(now: Date, distance: Double) {
        guard started else { return }
        if lapStart < now, !samples.isEmpty { lap(now: now, distance: distance) }
        finished = true
        write(end: now)
    }
    private func write(end: Date) {
        guard let url else { return }
        let data = fitFile(samples: samples, laps: laps, start: start, end: end)   // copies of the arrays, safe off the main queue
        queue.async { try? data.write(to: url, options: .atomic) }
    }
}
