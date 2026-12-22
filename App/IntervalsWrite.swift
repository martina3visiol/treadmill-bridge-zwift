// Writing to Intervals.icu: the text of a workout already in the calendar, a new workout in the calendar, a new workout in the library.
// Nothing here runs without the confirmation sheet, and the text a workout had before is copied to the Mac first.
import Foundation

struct LibraryFolder: Identifiable, Hashable {
    let id: Int
    let name: String
}

extension Intervals {
    private static func call(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Data {
        let id = Credentials.athleteId, key = Credentials.apiKey
        guard !id.isEmpty, !key.isEmpty else { throw IntervalsError.missingCredentials }
        guard let url = URL(string: "https://intervals.icu/api/v1/athlete/\(id)\(path)") else { throw IntervalsError.other("Invalid athlete ID.") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Basic " + Data("API_KEY:\(key)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw IntervalsError.http(h.statusCode) }
        return data
    }

    private static func newId(_ data: Data) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = o["id"] else { return "" }
        return "\(id)"
    }

    /// The library folders the athlete can put workouts in.
    static func folders() async throws -> [LibraryFolder] {
        let data = try await call("GET", "/folders")
        let list = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return list.compactMap { f in
            guard (f["type"] as? String) == "FOLDER", (f["canEdit"] as? Bool) != false, let id = f["id"] as? Int, let name = f["name"] as? String else { return nil }
            return LibraryFolder(id: id, name: name)
        }
    }

    /// Replaces the text of a workout in the calendar. Nothing else of it is changed.
    static func updateWorkoutText(eventId: String, text: String) async throws {
        _ = try await call("PUT", "/events/\(eventId)", body: ["description": text])
    }

    /// A new workout in the calendar on a day (yyyy-MM-dd).
    static func addToCalendar(name: String, text: String, day: String) async throws -> String {
        newId(try await call("POST", "/events", body: ["category": "WORKOUT", "start_date_local": day + "T00:00:00", "type": "Run", "name": name, "description": text]))
    }

    /// A new workout in a library folder.
    static func addToLibrary(name: String, text: String, folder: Int) async throws -> String {
        newId(try await call("POST", "/workouts", body: ["name": name, "description": text, "type": "Run", "folder_id": folder]))
    }
}

/// The text a workout had before it is replaced, kept in ~/Library/Application Support/Treadmill Bridge/Backups.
func backUpWorkoutText(name: String, text: String) -> URL? {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Treadmill Bridge/Backups", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
    let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    let url = dir.appendingPathComponent("\(f.string(from: Date())) \(safe).txt")
    do { try text.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
}
