// Turns Intervals.icu workout steps into flat blocks the treadmill can run.
// Speed comes from each step's pace (seconds per km); incline from an "i<N>p" token in the step text.
import Foundation

/// The connected treadmill's range, read over Bluetooth when it connects. Until then (and in the tests)
/// these are generic defaults (1–22 km/h, incline up to 12 %).
enum Limits {
    static var minSpeed = 1.0, maxSpeed = 22.0   // km/h
    static var maxIncline = 12.0                 // percent; 0 means the treadmill has no incline
    static var hasIncline: Bool { maxIncline > 0 }
}

struct Step: Decodable {
    struct Pace: Decodable { var start: Double?; var end: Double?; var value: Double?; var units: String? }
    var text: String?
    var reps: Int?
    var distance_m: Double?
    var duration_secs: Double?
    var pace: Pace?
    var steps: [Step]?

    private enum Keys: String, CodingKey { case text, reps, distance_m, distance, duration_secs, duration, pace, steps }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        reps = try c.decodeIfPresent(Int.self, forKey: .reps)
        // The connector says distance_m, the Intervals API says distance; both are metres.
        distance_m = try c.decodeIfPresent(Double.self, forKey: .distance_m) ?? c.decodeIfPresent(Double.self, forKey: .distance)
        duration_secs = try c.decodeIfPresent(Double.self, forKey: .duration_secs) ?? c.decodeIfPresent(Double.self, forKey: .duration)
        pace = try c.decodeIfPresent(Pace.self, forKey: .pace)
        steps = try c.decodeIfPresent([Step].self, forKey: .steps)
    }
}

struct Block: Equatable {
    var name: String
    var distance: Double        // metres; 0 when the block is timed
    var startSpeed: Double      // km/h at the start of the block
    var endSpeed: Double        // km/h at the end (equals startSpeed unless the pace is a range)
    var incline: Double         // percent
    var duration: Double = 0    // seconds; 0 when the block is measured by distance
    var section = ""           // the name of the group it belongs to ("Main"), when the workout gives one
    var group = -1              // which repeated group it is in, -1 for none
    var rep = 0, reps = 1       // repetition number and count inside that group
    var timed: Bool { distance <= 0 && duration > 0 }
    /// Rough length in seconds, used only to draw overall progress.
    var estimatedSeconds: Double { timed ? duration : distance / max(0.1, (startSpeed + endSpeed) / 2 / 3.6) }
}

struct WorkoutError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}

private let inclineToken = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])i(\d+(?:[.,]\d+)?)p(?![A-Za-z0-9])"#, options: [.caseInsensitive])

/// "i10p Press Lap" → (incline 10, name "Press Lap"). No token → incline 0.
func parseText(_ text: String?) -> (incline: Double, name: String) {
    let t = text ?? ""
    let range = NSRange(t.startIndex..., in: t)
    guard let m = inclineToken.firstMatch(in: t, range: range), let r = Range(m.range(at: 1), in: t) else {
        return (0, t.trimmingCharacters(in: .whitespaces))
    }
    let value = Double(t[r].replacingOccurrences(of: ",", with: ".")) ?? 0
    let name = inclineToken.stringByReplacingMatches(in: t, range: range, withTemplate: "").trimmingCharacters(in: .whitespaces)
    return (value, name)
}

func speedKmh(fromSecondsPerKm s: Double) -> Double { 3600 / s }

/// What the connected treadmill cannot do of this workout, from the given interval on. The workout itself is never refused for it:
/// the limits belong to the treadmill in use (or to none), and the app only sets what the treadmill allows.
func limitNote(_ blocks: [Block], from first: Int = 0) -> String? {
    var fast = 0, slow = 0, steep = 0
    for (i, b) in blocks.enumerated() where i >= first {
        if max(b.startSpeed, b.endSpeed) > Limits.maxSpeed + 0.05 { fast += 1 }
        if min(b.startSpeed, b.endSpeed) < Limits.minSpeed - 0.05 { slow += 1 }
        if b.incline > Limits.maxIncline + 0.05 { steep += 1 }
    }
    func n(_ k: Int) -> String { k == 1 ? "1 interval goes" : "\(k) intervals go" }
    var parts: [String] = []
    if fast > 0 { parts.append(String(format: "%@ above this treadmill's %.1f km/h: the app sets %.1f there.", n(fast), Limits.maxSpeed, Limits.maxSpeed)) }
    if slow > 0 { parts.append(String(format: "%@ below this treadmill's %.1f km/h: the app sets %.1f there.", n(slow), Limits.minSpeed, Limits.minSpeed)) }
    if steep > 0 {
        parts.append(Limits.hasIncline ? String(format: "%@ above this treadmill's %.0f %% incline: the app sets %.0f there.", n(steep), Limits.maxIncline, Limits.maxIncline)
                                       : "This treadmill has no incline: the incline of the intervals is ignored.")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}

/// The name of a group from its text: "Main\n7x" gives "Main", "8x" gives "".
private func groupLabel(_ text: String?) -> String {
    (text ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && $0.range(of: #"^\d+x$"#, options: [.regularExpression, .caseInsensitive]) == nil }
        .joined(separator: " ")
}

func blocks(from steps: [Step]) throws -> [Block] {
    var counter = 0
    return try flatten(steps, section: "", counter: &counter)
}

private func flatten(_ steps: [Step], section: String, counter: inout Int) throws -> [Block] {
    var out: [Block] = []
    for step in steps {
        if let inner = step.steps {
            counter += 1
            let id = counter, reps = max(1, step.reps ?? 1)
            let label = groupLabel(step.text), name = label.isEmpty ? section : label
            for r in 1...reps {
                var one = try flatten(inner, section: name, counter: &counter)
                for i in one.indices where one[i].group < 0 { one[i].group = id; one[i].rep = r; one[i].reps = reps }
                out += one
            }
            continue
        }
        let (incline, text) = parseText(step.text)
        let label = text.isEmpty ? "step \(out.count + 1)" : text
        let distance = (step.distance_m ?? 0) > 0 ? step.distance_m! : 0
        let duration = distance > 0 ? 0 : (step.duration_secs ?? 0)
        guard distance > 0 || duration > 0 else { throw WorkoutError("“\(label)” has no distance or time.") }
        guard let pace = step.pace, pace.units?.hasPrefix("sec") == true else { throw WorkoutError("“\(label)” has no pace (only zones). Add a pace to this step.") }
        let startSecs = pace.value ?? pace.start, endSecs = pace.value ?? pace.end ?? pace.start
        guard let a = startSecs, let b = endSecs, a > 0, b > 0 else { throw WorkoutError("“\(label)” has an unreadable pace.") }
        out.append(Block(name: label, distance: distance, startSpeed: speedKmh(fromSecondsPerKm: a), endSpeed: speedKmh(fromSecondsPerKm: b), incline: incline, duration: duration, section: section))
    }
    return out
}
