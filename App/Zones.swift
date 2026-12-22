// Your pace zones, as Intervals.icu has them (percent of your threshold speed), used to colour the workout profile.
// Read from Intervals at every launch and kept in a copy for when there is no network.
import SwiftUI

struct ZoneScale: Codable, Equatable {
    var thresholdKmh: Double
    var upper: [Double]        // the top of each zone, in percent of the threshold speed
    var names: [String]

    static let colors: [Color] = [Color(red: 0.39, green: 0.71, blue: 0.96), Color(red: 0.30, green: 0.76, blue: 0.54), Color(red: 1.0, green: 0.83, blue: 0.23),
                                  Color(red: 1.0, green: 0.57, blue: 0.17), Color(red: 1.0, green: 0.36, blue: 0.36)]

    func index(_ kmh: Double) -> Int {
        let pct = kmh / thresholdKmh * 100
        return min(upper.firstIndex { pct <= $0 } ?? upper.count - 1, Self.colors.count - 1)
    }
    func color(_ kmh: Double) -> Color { Self.colors[index(kmh)] }

    /// Until Intervals has answered: the zones it gave on 2026-12-20.
    static let fallback = ZoneScale(thresholdKmh: 3.6363637 * 3.6, upper: [72, 91, 97, 102, 999], names: ["Recovery", "Endurance", "Steady State", "Tempo", "Interval"])

    private static let key = "zoneScale"
    static var current: ZoneScale {
        get {
            if let d = UserDefaults.standard.data(forKey: key), let z = try? JSONDecoder().decode(ZoneScale.self, from: d) { return z }
            return fallback
        }
        set { if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: key) } }
    }
}
