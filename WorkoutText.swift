// The workout text of Intervals.icu (the lines you type: "- 0.2km 4:45 Pace i01p", "7x", section names) as blocks, and back.
// Only what the treadmill can run is understood: a length (km, mtr or time) and a pace or a speed. Whatever is not understood is reported, never guessed.
import Foundation

struct TextIssue: Equatable {
    var line: Int          // 0-based
    var message: String
    var isError: Bool      // an error makes the workout impossible to run; a note is only a hint
}

struct ParsedText {
    var blocks: [Block]
    var issues: [TextIssue]
    var hasErrors: Bool { issues.contains { $0.isError } }
}

private func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
private let repsLine = rx(#"^(\d+)x$"#)
private let kmToken = rx(#"(\d+(?:\.\d+)?)km(?!/)\b"#)   // not the "km" of a speed written as km/h
private let metresToken = rx(#"(\d+)mtr\b"#)
private let hoursToken = rx(#"(\d+)h(?![a-z])"#)
private let minutesToken = rx(#"(\d+)m(?!tr|i)(?![a-z])"#)
private let secondsToken = rx(#"(\d+)s\b"#)
private let paceToken = rx(#"(\d+:\d{2})(?:-(\d+:\d{2}))?\s*Pace\b"#)
private let speedToken = rx(#"(\d+(?:[.,]\d+)?)(?:-(\d+(?:[.,]\d+)?))?\s*(?:kph|km/h)\b"#)

private func firstMatch(_ r: NSRegularExpression, in s: String) -> [String]? {
    guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
}
private func paceSeconds(_ s: String) -> Double? {
    let p = s.split(separator: ":"); guard p.count == 2, let m = Double(p[0]), let x = Double(p[1]), m * 60 + x > 0 else { return nil }
    return m * 60 + x
}

func parseWorkoutText(_ text: String) -> ParsedText {
    var out: [Block] = [], issues: [TextIssue] = []
    var section = "", groupCounter = 0
    var repsPending = 1, inGroup = false, groupBlocks: [Block] = []

    func flush() {
        guard inGroup else { return }
        groupCounter += 1
        for r in 1...repsPending {
            for var b in groupBlocks { b.group = groupCounter; b.rep = r; b.reps = repsPending; out.append(b) }
        }
        groupBlocks = []; repsPending = 1; inGroup = false
    }

    for (i, raw) in text.components(separatedBy: "\n").enumerated() {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { flush(); continue }
        if let m = firstMatch(repsLine, in: line), let n = Int(m[1]) { flush(); repsPending = max(1, n); inGroup = true; continue }
        if !line.hasPrefix("-") { flush(); section = line; continue }

        var body = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
        let (incline, _) = parseText(body)
        if let m = firstMatch(try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9])i(\d+(?:[.,]\d+)?)p(?![A-Za-z0-9])"#, options: [.caseInsensitive]), in: body) { body = body.replacingOccurrences(of: m[0], with: " ") }

        var distance = 0.0, duration = 0.0
        if let m = firstMatch(kmToken, in: body), let v = Double(m[1]) { distance = v * 1000 }
        else if let m = firstMatch(metresToken, in: body), let v = Double(m[1]) { distance = v }
        else {
            if let m = firstMatch(hoursToken, in: body), let v = Double(m[1]) { duration += v * 3600 }
            if let m = firstMatch(minutesToken, in: body), let v = Double(m[1]) {
                duration += v * 60
                if v > 180 { issues.append(TextIssue(line: i, message: "\(Int(v))m is read as \(Int(v)) minutes. For metres write \(Int(v))mtr", isError: false)) }
            }
            if let m = firstMatch(secondsToken, in: body), let v = Double(m[1]) { duration += v }
        }
        if distance <= 0 && duration <= 0 { issues.append(TextIssue(line: i, message: "Step has no length or time (like 0.2km, 800mtr or 3m)", isError: true)); continue }

        var v0 = 0.0, v1 = 0.0
        if let m = firstMatch(paceToken, in: body), let a = paceSeconds(m[1]) {
            v0 = 3600 / a; v1 = m[2].isEmpty ? v0 : (paceSeconds(m[2]).map { 3600 / $0 } ?? v0)
        } else if let m = firstMatch(speedToken, in: body), let a = Double(m[1].replacingOccurrences(of: ",", with: ".")) {
            v0 = a; v1 = m[2].isEmpty ? a : (Double(m[2].replacingOccurrences(of: ",", with: ".")) ?? a)
        } else { issues.append(TextIssue(line: i, message: "Step has no pace or speed (like 5:40 Pace or 10.6kph)", isError: true)); continue }
        if v0 <= 0 || v1 <= 0 { issues.append(TextIssue(line: i, message: "Unreadable pace or speed", isError: true)); continue }

        let b = Block(name: "step \(out.count + groupBlocks.count + 1)", distance: distance, startSpeed: v0, endSpeed: v1, incline: incline, duration: duration, section: section)
        if inGroup { groupBlocks.append(b) } else { out.append(b) }
    }
    flush()
    return ParsedText(blocks: out, issues: issues)
}

// MARK: speed and pace, back and forth

private func fmtPace(_ kmh: Double) -> String { let t = Int((3600 / kmh).rounded()); return String(format: "%d:%02d", t / 60, t % 60) }

/// Intervals does not understand km/h: every speed becomes a pace, rounded to the second.
func toPaceText(_ text: String) -> String {
    let r = speedToken
    var out = text, matches = r.matches(in: text, range: NSRange(text.startIndex..., in: text))
    matches.reverse()
    for m in matches {
        guard let whole = Range(m.range, in: out), let a = Range(m.range(at: 1), in: out), let va = Double(out[a].replacingOccurrences(of: ",", with: ".")), va > 0 else { continue }
        var rep = fmtPace(va)
        if let b = Range(m.range(at: 2), in: out), let vb = Double(out[b].replacingOccurrences(of: ",", with: ".")), vb > 0 { rep += "-" + fmtPace(vb) }
        out.replaceSubrange(whole, with: rep + " Pace")
    }
    return out
}

/// The same workout written in km/h with one decimal, like the console shows it. The total time can differ by a few seconds from the paces.
func toKphText(_ text: String) -> String {
    var out = text, matches = paceToken.matches(in: text, range: NSRange(text.startIndex..., in: text))
    matches.reverse()
    for m in matches {
        guard let whole = Range(m.range, in: out), let a = Range(m.range(at: 1), in: out), let sa = paceSeconds(String(out[a])) else { continue }
        var rep = String(format: "%.1f", 3600 / sa)
        if let b = Range(m.range(at: 2), in: out), let sb = paceSeconds(String(out[b])) { rep += String(format: "-%.1f", 3600 / sb) }
        out.replaceSubrange(whole, with: rep + "kph")
    }
    return out
}

// MARK: blocks as text (for a workout that has no text of its own)

func workoutText(from blocks: [Block]) -> String {
    func length(_ b: Block) -> String {
        if b.timed { let s = Int(b.duration.rounded()); return s % 60 == 0 ? "\(s / 60)m" : s < 60 ? "\(s)s" : "\(s / 60)m\(s % 60)s" }
        return b.distance >= 1000 || b.distance.truncatingRemainder(dividingBy: 100) == 0 ? String(format: "%g", b.distance / 1000) + "km" : String(format: "%.0f", b.distance) + "mtr"
    }
    func step(_ b: Block) -> String {
        let pace = b.startSpeed == b.endSpeed ? fmtPace(b.startSpeed) : fmtPace(b.startSpeed) + "-" + fmtPace(b.endSpeed)
        let inc = b.incline > 0 || b.group >= 0 ? " " + (b.incline.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "i%02.0fp", b.incline) : String(format: "i%gp", b.incline)) : ""
        return "- " + (b.incline > 0 || b.group >= 0 ? String(inc.dropFirst()) + " " : "") + length(b) + (b.startSpeed == b.endSpeed ? " " : " ramp ") + pace + " Pace"
    }
    var lines: [String] = [], lastSection = "", i = 0
    while i < blocks.count {
        let b = blocks[i]
        if b.section != lastSection { if !lines.isEmpty { lines.append("") }; if !b.section.isEmpty { lines.append(b.section) }; lastSection = b.section }
        if b.group >= 0, b.reps > 1 {
            lines.append("\(b.reps)x")
            var j = i
            while j < blocks.count, blocks[j].group == b.group, blocks[j].rep == 1 { lines.append(step(blocks[j])); j += 1 }
            while j < blocks.count, blocks[j].group == b.group { j += 1 }
            lines.append(""); i = j
        } else { lines.append(step(b)); i += 1 }
    }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: line differences, for the confirmation

struct DiffLine: Identifiable {
    enum Kind { case same, removed, added }
    let id = UUID()
    let kind: Kind
    let text: String
}

func lineDiff(_ old: String, _ new: String) -> [DiffLine] {
    let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
    var lcs = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
    for i in stride(from: a.count - 1, through: 0, by: -1) {
        for j in stride(from: b.count - 1, through: 0, by: -1) {
            lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
        }
    }
    var out: [DiffLine] = [], i = 0, j = 0
    while i < a.count || j < b.count {
        if i < a.count, j < b.count, a[i] == b[j] { out.append(DiffLine(kind: .same, text: a[i])); i += 1; j += 1 }
        else if i < a.count, j == b.count || lcs[i + 1][j] >= lcs[i][j + 1] { out.append(DiffLine(kind: .removed, text: a[i])); i += 1 }      // a removed line is shown before the line that replaces it
        else { out.append(DiffLine(kind: .added, text: b[j])); j += 1 }
    }
    return out
}


/// "Easy moring" → "Easy moring (v2)", "Easy moring (v2)" → "Easy moring (v3)". Skips names already taken.
func nextVersionName(_ name: String, taken: [String] = []) -> String {
    var base = name.trimmingCharacters(in: .whitespaces), n = 1
    if let m = base.range(of: #" \(v(\d+)\)$"#, options: .regularExpression) {
        n = Int(base[m].filter(\.isNumber)) ?? 1
        base = String(base[..<m.lowerBound])
    }
    var candidate = ""
    repeat { n += 1; candidate = "\(base) (v\(n))" } while taken.contains(candidate)
    return candidate
}
