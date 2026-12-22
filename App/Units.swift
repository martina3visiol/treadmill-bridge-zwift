// Kilometres or miles for the run screen (chosen in Settings). The workout table always shows both.
import Foundation

enum Units: String, CaseIterable, Identifiable {
    case km, mi
    var id: String { rawValue }
    static let mile = 1.609344

    static var current: Units {
        get { Units(rawValue: UserDefaults.standard.string(forKey: "runUnits") ?? "") ?? .km }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "runUnits") }
    }
    var title: String { self == .km ? "Kilometres" : "Miles" }
    var speedLabel: String { self == .km ? "km/h" : "mph" }
    var paceLabel: String { self == .km ? "/km" : "/mi" }
    var distanceLabel: String { self == .km ? "km" : "mi" }
    func speed(_ kmh: Double) -> Double { self == .km ? kmh : kmh / Self.mile }
    func paceSeconds(_ kmh: Double) -> Double { 3600 / speed(kmh) }
    func distance(_ km: Double) -> Double { self == .km ? km : km / Self.mile }
}
