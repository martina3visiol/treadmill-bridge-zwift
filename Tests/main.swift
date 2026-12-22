import Foundation

func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { exitCode = 1 } }
var exitCode: Int32 = 0

// The steps exactly as Intervals returned them for "Hill reps".
let json = """
[{"duration_secs":517,"distance_m":1500,"pace":{"start":360,"end":330,"units":"secs"}},
 {"text":"8x","reps":8,"duration_secs":2048,"distance_m":3680,"steps":[
   {"text":"i10p","duration_secs":76,"distance_m":210,"pace":{"value":360,"units":"secs"}},
   {"text":"i0p Press Lap","duration_secs":180,"distance_m":250,"pace":{"value":720,"units":"secs"}}]},
 {"duration_secs":689,"distance_m":2000,"pace":{"start":360,"end":330,"units":"secs"}}]
"""
let steps = try! JSONDecoder().decode([Step].self, from: Data(json.utf8))
let list = try! blocks(from: steps)
for b in list.prefix(4) + list.suffix(1) {
    print(String(format: "  %-12@ %5.0f m  %4.1f→%4.1f km/h  %4.1f%%", b.name as NSString, b.distance, b.startSpeed, b.endSpeed, b.incline))
}
check(list.count == 18, "1 + 8×2 + 1 = 18 blocks")
check(list.reduce(0) { $0 + $1.distance } == 7180, "total distance 7180 m")
check(abs(list[0].startSpeed - 10.0) < 0.01 && abs(list[0].endSpeed - 10.909) < 0.01, "warm-up ramps 10.0 → 10.9 km/h")
check(list[1].incline == 10 && abs(list[1].startSpeed - 10.0) < 0.01, "rep: 10% at 10.0 km/h")
check(list[2].incline == 0 && abs(list[2].startSpeed - 5.0) < 0.01 && list[2].name == "Press Lap", "recovery: 0% at 5.0 km/h, name kept")
check(list[17].incline == 0, "cool-down defaults to 0%")

check(parseText("i2.5p").incline == 2.5 && parseText("i2,5p").incline == 2.5, "decimal incline, dot or comma")
check(parseText("Hip 5p").incline == 0 && parseText("hill").incline == 0, "ordinary words are not incline")
check(parseText("I12P x").incline == 12, "case-insensitive")

func fails(_ j: String) -> String? {
    do { _ = try blocks(from: try JSONDecoder().decode([Step].self, from: Data(j.utf8))); return nil } catch { return "\(error)" }
}
check(fails(#"[{"distance_m":100,"text":"i13p","pace":{"value":360,"units":"secs"}}]"#) == nil, "13% incline is accepted: the limits belong to the treadmill, not to the workout")
check(fails(#"[{"distance_m":100,"pace":{"value":150,"units":"secs"}}]"#) == nil, "24 km/h is accepted")
let fastBlocks = try! blocks(from: try! JSONDecoder().decode([Step].self, from: Data(#"[{"distance_m":100,"text":"i13p","pace":{"value":150,"units":"secs"}},{"distance_m":100,"pace":{"value":360,"units":"secs"}}]"#.utf8)))
check(limitNote(fastBlocks)?.contains("1 interval goes above this treadmill's 22.0 km/h") == true, "limit note names the fast interval (default limits 1-22 km/h)")
check(limitNote(fastBlocks)?.contains("above this treadmill's 12 % incline") == true, "limit note names the steep interval")
check(limitNote(fastBlocks, from: 1) == nil, "limit note only looks from the chosen interval on")
check(fails(#"[{"distance_m":100,"power":{"start":1,"end":2,"units":"power_zone"}}]"#) != nil, "zones without pace rejected")
check(fails(#"[{"duration_secs":60,"pace":{"value":360,"units":"secs"}}]"#) == nil, "timed step accepted")
check(fails(#"[{"text":"x","pace":{"value":360,"units":"secs"}}]"#) != nil, "step without distance or time rejected")
let timed = try! blocks(from: try! JSONDecoder().decode([Step].self, from: Data(#"[{"duration":300,"text":"i2p","pace":{"start":420,"end":360,"units":"secs"}}]"#.utf8)))
check(timed[0].timed && timed[0].duration == 300 && timed[0].distance == 0 && timed[0].incline == 2, "timed block: 300 s, 2%, API name 'duration'")
check(list[2].distance == 250 && !list[2].timed, "distance wins when a step has both")

// MARK: groups as Intervals really sends them ("Main\n7x")
let realSteps = try! JSONDecoder().decode([Step].self, from: Data(#"[{"pace":{"units":"secs","value":360},"distance":100,"duration":36},{"reps":7,"text":"Main\n7x","steps":[{"pace":{"units":"secs","value":285},"text":"i01p","distance":200,"duration":57},{"pace":{"units":"secs","value":340},"text":"i00p","distance":800,"duration":272}],"distance":7000,"duration":2303},{"pace":{"units":"secs","value":340},"distance":1000,"duration":340}]"#.utf8))
let realBlocks = try! blocks(from: realSteps)
check(realBlocks.count == 16, "real Easy moring: 16 intervals (got \(realBlocks.count))")
check(realBlocks[1].section == "Main" && realBlocks[1].reps == 7 && realBlocks[1].rep == 1 && realBlocks[14].rep == 7, "group keeps its name and the repetition numbers")
check(realBlocks[0].group == -1 && realBlocks[15].group == -1 && realBlocks[1].group == realBlocks[2].group, "steps outside a group have none; the two of a repetition share it")
check(realBlocks[1].incline == 1 && realBlocks[2].incline == 0, "incline tokens inside the group")

// MARK: the workout text
let easyText = """
Warmup
- 2km ramp 6:00-5:00 Pace
- 0.1km 6:00 Pace

Main
7x
- i01p 0.2km 4:45 Pace
- i00p 0.8km 5:40 Pace

Cool Down
- 1km ramp 5:40-7:00 Pace
"""
let pt = parseWorkoutText(easyText)
check(pt.issues.isEmpty && pt.blocks.count == 17, "text: Easy moring is 17 intervals, nothing to fix (got \(pt.blocks.count), \(pt.issues.count) issues)")
check(abs(pt.blocks[0].startSpeed - 10.0) < 0.01 && abs(pt.blocks[0].endSpeed - 12.0) < 0.01 && pt.blocks[0].distance == 2000, "text: warm-up ramp 6:00-5:00 goes 10.0 up to 12.0 km/h over 2 km")
check(abs(pt.blocks[16].startSpeed - 10.59) < 0.01 && abs(pt.blocks[16].endSpeed - 8.57) < 0.01, "text: cool-down ramp 5:40-7:00 goes down, 10.6 to 8.6 km/h")
check(pt.blocks[2].incline == 1 && pt.blocks[3].incline == 0 && pt.blocks[2].reps == 7 && pt.blocks[14].rep == 7 && pt.blocks[2].section == "Main", "text: repetitions, incline tokens and the section name")
let totalText = pt.blocks.reduce(0) { $0 + $1.estimatedSeconds }
let kph = parseWorkoutText(toKphText(easyText))
let kphTime = kph.blocks.reduce(0) { $0 + $1.estimatedSeconds }
check(kph.issues.isEmpty && abs(kphTime - totalText) / totalText < 0.01, "text: paces written as km/h keep the total time within 1% (\(Int(kphTime)) s against \(Int(totalText)) s)")
check(toKphText("- 0.2km 4:45 Pace") == "- 0.2km 12.6kph" && toKphText("- 2km ramp 6:00-5:00 Pace") == "- 2km ramp 10.0-12.0kph", "text: paces become km/h with one decimal (4:45 is 12.6, 6:00-5:00 is 10.0-12.0)")
do { let r = parseWorkoutText("- 3m 10.6km/h\n- 800mtr 12 km/h"); check(r.issues.isEmpty && r.blocks.count == 2 && r.blocks[0].duration == 180 && r.blocks[0].distance == 0 && r.blocks[1].distance == 800, "text: the km of km/h is a speed, not a distance (3m 10.6km/h is 3 minutes)") }
check(toPaceText("- 0.2km 12.6kph") == "- 0.2km 4:46 Pace" && toPaceText("- 1km 10-12 km/h") == "- 1km 6:00-5:00 Pace", "text: km/h becomes pace (12.6kph is 4:46 Pace, 10-12 km/h is 6:00-5:00)")
check(parseWorkoutText("- 0.2km").issues.first?.isError == true && parseWorkoutText("- 4:45 Pace").issues.first?.isError == true, "text: a step with no pace or no length is an error")
check(parseWorkoutText("- 800m 5:40 Pace").issues.first?.isError == false, "text: 800m is read as minutes and the editor says so")
let mixed = parseWorkoutText("- 3m 15:00 Pace\n- 200mtr 5:00 Pace\n- 1m30s 6:00 Pace\n- 0.1km 5:00 Pace")
check(mixed.blocks.count == 4 && mixed.blocks[0].timed && mixed.blocks[0].duration == 180 && mixed.blocks[1].distance == 200 && mixed.blocks[2].duration == 90, "text: time and distance can be mixed")
let back = parseWorkoutText(workoutText(from: realBlocks))
check(back.issues.isEmpty && back.blocks.count == realBlocks.count && abs(back.blocks.reduce(0) { $0 + $1.estimatedSeconds } - realBlocks.reduce(0) { $0 + $1.estimatedSeconds }) < 2, "text: blocks written as text and read again keep the workout (\(back.blocks.count) vs \(realBlocks.count))")

// MARK: the difference shown before writing to Intervals
let d1 = lineDiff("a\nb\nc", "a\nB\nc\nd")
check(d1.map { "\($0.kind)" } == ["same", "removed", "added", "same", "added"] && d1[1].text == "b" && d1[2].text == "B" && d1[4].text == "d", "diff: a changed line is shown removed then added, a new line added")
check(nextVersionName("Easy moring") == "Easy moring (v2)" && nextVersionName("Easy moring (v2)") == "Easy moring (v3)" && nextVersionName("Easy moring", taken: ["Easy moring (v2)"]) == "Easy moring (v3)", "version name: v2, v3, and a taken one is skipped")
check(lineDiff("x\ny", "x\ny").allSatisfy { $0.kind == .same }, "diff: equal texts have no change")
check(lineDiff("", "a").contains { $0.kind == .added && $0.text == "a" }, "diff: a new workout is all additions")

// MARK: FIT file
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
var fsamples: [FitSample] = []
for i in 0..<120 { fsamples.append(FitSample(time: t0.addingTimeInterval(Double(i)), distance: Double(i) * 3.0, speed: 10.8, incline: i < 60 ? 0 : 2, heartRate: i < 10 ? 0 : 140)) }
let flaps = [FitLap(start: t0, end: t0.addingTimeInterval(60), startDistance: 0, endDistance: 180), FitLap(start: t0.addingTimeInterval(60), end: t0.addingTimeInterval(120), startDistance: 180, endDistance: 360)]
let fit = fitFile(samples: fsamples, laps: flaps, start: t0, end: t0.addingTimeInterval(120))
func le(_ d: Data, _ o: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(d[d.startIndex + o + $1]) << (8 * $1) } }
check(fit.count > 14 && fit[0] == 14 && String(decoding: fit[8..<12], as: UTF8.self) == ".FIT", "FIT header: 14 bytes, .FIT")
check(UInt16(le(fit, 12, 2)) == fitCRC(fit.prefix(12)), "FIT header CRC")
check(le(fit, 4, 4) == fit.count - 16, "FIT data size matches the file")
check(UInt16(le(fit, fit.count - 2, 2)) == fitCRC(fit.prefix(fit.count - 2)), "FIT file CRC")
// walk the messages with an independent reader
var defs: [Int: (global: Int, fields: [(Int, Int)])] = [:], counts: [Int: Int] = [:], pos = 14, lastRecord: [Int: Int] = [:]
var sessionDistance = 0, sessionSport = -1, sessionSub = -1, firstHR = -1, lastGrade = 0
while pos < fit.count - 2 {
    let h = Int(fit[pos]); pos += 1
    if h & 0x40 != 0 {
        let n = Int(fit[pos + 4]); let global = le(fit, pos + 2, 2)      // after the header byte: reserved, arch, global (2), count
        defs[h & 0x0F] = (global, (0..<n).map { (Int(fit[pos + 5 + $0 * 3]), Int(fit[pos + 6 + $0 * 3])) }); pos += 5 + n * 3
    } else if let d = defs[h & 0x0F] {
        var off = pos, vals: [Int: Int] = [:]
        for (num, size) in d.fields { vals[num] = le(fit, off, size); off += size }
        counts[d.global, default: 0] += 1
        if d.global == 18 { sessionDistance = vals[9] ?? 0; sessionSport = vals[5] ?? -1; sessionSub = vals[6] ?? -1 }
        if d.global == 20 { if firstHR < 0 { firstHR = vals[3] ?? -1 }; lastGrade = vals[9] ?? 0 }
        pos = off
    } else { check(false, "FIT: data message without definition"); break }
}
check(pos == fit.count - 2, "FIT messages fill the data section exactly")
check(counts[20] == 120 && counts[19] == 2 && counts[18] == 1 && counts[0] == 1 && counts[34] == 1, "FIT: 120 records, 2 laps, 1 session, file_id, activity")
check(sessionDistance == 35700, "FIT session distance 357.00 m (got \(sessionDistance))")
check(sessionSport == 1 && sessionSub == 1, "FIT sport running, sub-sport treadmill")
check(firstHR == 0xFF, "FIT heart rate invalid before the strap reads")
check(lastGrade == 200, "FIT grade 2.00 %")
exit(exitCode)
