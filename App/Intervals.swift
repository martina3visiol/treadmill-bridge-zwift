// Reads today's planned run workouts from Intervals.icu. The API key lives in the macOS Keychain,
// the athlete ID in UserDefaults. Neither is ever written to a file or a log.
import Foundation
import Security

enum Credentials {
    private static let service = "TreadmillBridge", account = "intervals-api-key"

    static var athleteId: String {
        get { UserDefaults.standard.string(forKey: "athleteId") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "athleteId") }
    }

    static var apiKey: String {
        get {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
            var out: AnyObject?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
            return String(data: d, encoding: .utf8) ?? ""
        }
        set {
            let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
            SecItemDelete(base as CFDictionary)
            let key = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            var add = base; add[kSecValueData as String] = Data(key.utf8)
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

struct PlannedWorkout: Identifiable {
    var id: String
    var name: String
    var type: String
    var steps: [Step]
    var description = ""      // the workout text as written in Intervals
}

private struct Event: Decodable {
    struct Doc: Decodable { var steps: [Step]? }
    var id: Int?
    var name: String?
    var category: String?
    var type: String?
    var workout_doc: Doc?
    var description: String?
}

enum IntervalsError: Error, CustomStringConvertible {
    case missingCredentials, http(Int), other(String)
    var description: String {
        switch self {
        case .missingCredentials: return "Enter your Intervals.icu athlete ID and API key in Settings."
        case .http(401), .http(403): return "Intervals.icu refused the key. Check the API key and athlete ID."
        case .http(let c): return "Intervals.icu answered with an error (HTTP \(c))."
        case .other(let s): return s
        }
    }
}

enum Intervals {
    /// Planned run workouts for one day (yyyy-MM-dd).
    static func workouts(on day: String) async throws -> [PlannedWorkout] {
        let id = Credentials.athleteId, key = Credentials.apiKey
        guard !id.isEmpty, !key.isEmpty else { throw IntervalsError.missingCredentials }
        var c = URLComponents(string: "https://intervals.icu/api/v1/athlete/\(id)/events")!
        c.queryItems = [URLQueryItem(name: "oldest", value: day), URLQueryItem(name: "newest", value: day)]
        guard let url = c.url else { throw IntervalsError.other("Invalid athlete ID.") }
        var req = URLRequest(url: url)
        req.setValue("Basic " + Data("API_KEY:\(key)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw IntervalsError.http(h.statusCode) }
        let events: [Event]
        do { events = try JSONDecoder().decode([Event].self, from: data) }
        catch { throw IntervalsError.other("Could not read the Intervals.icu answer: \(error.localizedDescription)") }
        return events.compactMap { e in
            guard e.category == "WORKOUT", let t = e.type, t.contains("Run"), let steps = e.workout_doc?.steps, !steps.isEmpty else { return nil }
            return PlannedWorkout(id: String(e.id ?? 0), name: e.name ?? "Workout", type: t, steps: steps, description: e.description ?? "")
        }
    }

    /// The pace zones of the run settings. Failing to read them is never a problem: the last known zones stay.
    static func loadZones() async {
        let id = Credentials.athleteId, key = Credentials.apiKey
        guard !id.isEmpty, !key.isEmpty, let url = URL(string: "https://intervals.icu/api/v1/athlete/\(id)/sport-settings") else { return }
        var req = URLRequest(url: url)
        req.setValue("Basic " + Data("API_KEY:\(key)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        for s in list {
            guard let types = s["types"] as? [String], types.contains(where: { $0.contains("Run") }),
                  let upper = (s["pace_zones"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), upper.count >= 2,
                  let thr = (s["threshold_pace"] as? NSNumber)?.doubleValue, thr > 0 else { continue }
            let names = (s["pace_zone_names"] as? [String]) ?? ZoneScale.fallback.names
            ZoneScale.current = ZoneScale(thresholdKmh: thr * 3.6, upper: upper, names: names)
            return
        }
    }

    static func today() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f.string(from: Date())
    }
}

/// 5 minutes at 4 km/h (900 s/km), flat: a gentle first test on the belt.
/// Preset workouts menu: runs without Intervals or a key.
let presetLubeJSON = """
[{"duration_secs":300,"pace":{"value":900,"units":"secs"}}]
"""
