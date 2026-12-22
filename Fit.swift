// Writes a Garmin FIT activity file (running, treadmill) from what the belt actually did.
// Foundation only, so the unit tests can compile it on its own.
import Foundation

struct FitSample { var time: Date; var distance: Double; var speed: Double; var incline: Double; var heartRate: Int }   // metres, km/h, %, bpm (0 = none)
struct FitLap { var start: Date; var end: Date; var startDistance: Double; var endDistance: Double }

private let fitEpoch: TimeInterval = 631_065_600     // 1989-12-31 00:00 UTC
private func fitTime(_ d: Date) -> UInt32 { UInt32(max(0, d.timeIntervalSince1970 - fitEpoch)) }
private func scaled(_ v: Double, _ k: Double) -> Int64 { Int64((max(0, v) * k).rounded()) }

private struct Body {
    var data = Data()
    mutating func define(_ local: UInt8, _ global: UInt16, _ fields: [(num: UInt8, size: UInt8, type: UInt8)]) {
        data += [0x40 | local, 0, 0, UInt8(global & 0xff), UInt8(global >> 8), UInt8(fields.count)]
        for f in fields { data += [f.num, f.size, f.type] }
    }
    /// One data message: each value is written little-endian in the size its definition gave.
    mutating func row(_ local: UInt8, _ values: [(Int64, Int)]) {
        data.append(local)
        for (v, size) in values { var x = UInt64(bitPattern: v); for _ in 0..<size { data.append(UInt8(x & 0xff)); x >>= 8 } }
    }
}

func fitCRC(_ bytes: Data, seed: UInt16 = 0) -> UInt16 {
    let t: [UInt16] = [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401, 0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]
    var crc = seed
    for b in bytes {
        var tmp = t[Int(crc & 0xF)]; crc = (crc >> 4) & 0x0FFF; crc = crc ^ tmp ^ t[Int(b & 0xF)]
        tmp = t[Int(crc & 0xF)]; crc = (crc >> 4) & 0x0FFF; crc = crc ^ tmp ^ t[Int((b >> 4) & 0xF)]
    }
    return crc
}

func fitFile(samples: [FitSample], laps lapList: [FitLap], start: Date, end: Date) -> Data {
    var w = Body()
    let t0 = fitTime(start), t1 = fitTime(end)
    let elapsed = max(0, end.timeIntervalSince(start))
    let total = samples.last?.distance ?? 0
    let hrs = samples.map(\.heartRate).filter { $0 > 0 }

    // file_id: type activity, manufacturer "development", created at start
    w.define(0, 0, [(0, 1, 0x00), (1, 2, 0x84), (2, 2, 0x84), (3, 4, 0x8C), (4, 4, 0x86)])
    w.row(0, [(4, 1), (255, 2), (1, 2), (Int64(t0), 4), (Int64(t0), 4)])
    // event: timer start
    w.define(1, 21, [(253, 4, 0x86), (0, 1, 0x00), (1, 1, 0x00)])
    w.row(1, [(Int64(t0), 4), (0, 1), (0, 1)])
    // records, one per second
    w.define(2, 20, [(253, 4, 0x86), (5, 4, 0x86), (6, 2, 0x84), (3, 1, 0x02), (9, 2, 0x83), (2, 2, 0x84)])
    var altitude = 0.0, ascent = 0.0, previous = 0.0, maxSpeed = 0.0
    for s in samples {
        let step = max(0, s.distance - previous); previous = s.distance
        let climb = step * s.incline / 100
        altitude += climb; if climb > 0 { ascent += climb }
        maxSpeed = max(maxSpeed, s.speed)
        w.row(2, [(Int64(fitTime(s.time)), 4), (scaled(s.distance, 100), 4), (scaled(s.speed / 3.6, 1000), 2),
                  (s.heartRate > 0 ? Int64(min(254, s.heartRate)) : 0xFF, 1), (Int64((s.incline * 100).rounded()), 2),
                  (Int64(max(0, min(65534, (altitude + 500) * 5)).rounded()), 2)])
    }
    // laps
    let laps = lapList.isEmpty ? [FitLap(start: start, end: end, startDistance: 0, endDistance: total)] : lapList
    w.define(3, 19, [(253, 4, 0x86), (254, 2, 0x84), (2, 4, 0x86), (7, 4, 0x86), (8, 4, 0x86), (9, 4, 0x86), (0, 1, 0x00), (1, 1, 0x00)])
    for (i, l) in laps.enumerated() {
        let d = max(0, l.end.timeIntervalSince(l.start))
        w.row(3, [(Int64(fitTime(l.end)), 4), (Int64(i), 2), (Int64(fitTime(l.start)), 4), (scaled(d, 1000), 4), (scaled(d, 1000), 4),
                  (scaled(l.endDistance - l.startDistance, 100), 4), (9, 1), (1, 1)])
    }
    // event: timer stop
    w.row(1, [(Int64(t1), 4), (0, 1), (4, 1)])
    // session
    w.define(4, 18, [(253, 4, 0x86), (254, 2, 0x84), (2, 4, 0x86), (7, 4, 0x86), (8, 4, 0x86), (9, 4, 0x86), (5, 1, 0x00), (6, 1, 0x00),
                     (26, 2, 0x84), (14, 2, 0x84), (15, 2, 0x84), (16, 1, 0x02), (17, 1, 0x02), (22, 2, 0x84), (0, 1, 0x00), (1, 1, 0x00)])
    let avg = elapsed > 0 ? total / elapsed : 0
    w.row(4, [(Int64(t1), 4), (0, 2), (Int64(t0), 4), (scaled(elapsed, 1000), 4), (scaled(elapsed, 1000), 4), (scaled(total, 100), 4),
              (1, 1), (1, 1),                                   // running, treadmill
              (Int64(laps.count), 2), (scaled(avg, 1000), 2), (scaled(maxSpeed / 3.6, 1000), 2),
              (hrs.isEmpty ? 0xFF : Int64(hrs.reduce(0, +) / hrs.count), 1), (hrs.isEmpty ? 0xFF : Int64(min(254, hrs.max()!)), 1),
              (Int64(ascent.rounded()), 2), (8, 1), (1, 1)])
    // activity
    w.define(5, 34, [(253, 4, 0x86), (0, 4, 0x86), (1, 2, 0x84), (2, 1, 0x00), (3, 1, 0x00), (4, 1, 0x00)])
    w.row(5, [(Int64(t1), 4), (scaled(elapsed, 1000), 4), (1, 2), (0, 1), (26, 1), (1, 1)])

    var header = Data([14, 0x20, UInt8(2132 & 0xff), UInt8(2132 >> 8)])
    let size = UInt32(w.data.count)
    header += [UInt8(size & 0xff), UInt8((size >> 8) & 0xff), UInt8((size >> 16) & 0xff), UInt8(size >> 24)]
    header += Data(".FIT".utf8)
    let hc = fitCRC(header)
    header += [UInt8(hc & 0xff), UInt8(hc >> 8)]
    var out = header + w.data
    let fc = fitCRC(out)
    out += [UInt8(fc & 0xff), UInt8(fc >> 8)]
    return out
}
