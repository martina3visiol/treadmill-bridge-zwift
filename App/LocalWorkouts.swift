// Workouts kept on this Mac: one text file each, in ~/Library/Application Support/Treadmill Bridge/Workouts, written in the Intervals syntax.
// They need no network and are never sent anywhere.
import Foundation

struct LocalWorkout {
    let file: String       // the file name, with .txt
    let name: String
    let text: String
}

enum LocalWorkouts {
    static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Treadmill Bridge/Workouts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func fileName(for name: String) -> String {
        let safe = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return (safe.isEmpty ? "Workout" : safe) + ".txt"
    }
    static func exists(name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(fileName(for: name)).path) }

    static func all() -> [LocalWorkout] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
                return LocalWorkout(file: url.lastPathComponent, name: url.deletingPathExtension().lastPathComponent, text: text)
            }
    }

    @discardableResult
    static func save(name: String, text: String) throws -> URL {
        let url = folder.appendingPathComponent(fileName(for: name))
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func delete(file: String) throws { try FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
}
