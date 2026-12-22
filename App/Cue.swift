// The countdown sounds. Each one is a fresh player made from sounds kept in memory, and the ones that must be a second apart are put on the audio clock
// of the Mac together, so a late timer cannot move them.
import Foundation
import AVFoundation

enum Cue {
    static var volume: Double {
        get { UserDefaults.standard.object(forKey: "cueVolume") as? Double ?? 1.0 }
        set { UserDefaults.standard.set(min(1, max(0.05, newValue)), forKey: "cueVolume") }
    }
    /// Where a problem with a sound is written (the log of the app).
    static var report: ((String) -> Void)?
    /// Only for tests: where the sound files are, when the app bundle is not there.
    static var soundsFolder: URL?

    private static var sounds: [String: Data] = [:]
    /// Players that are playing or waiting for their time; a player that is let go stops.
    private static var live: [AVAudioPlayer] = []
    private static var scheduled: [AVAudioPlayer] = []
    private static var silence: AVAudioPlayer?
    /// The pause between asking and hearing, so that the first sound is not cut while the output wakes.
    private static let lead = 0.12

    private static func make(_ name: String) -> AVAudioPlayer? {
        if sounds[name] == nil {
            let url = Bundle.main.url(forResource: name, withExtension: "wav") ?? soundsFolder?.appendingPathComponent(name + ".wav")
            if let url, let data = try? Data(contentsOf: url) { sounds[name] = data }
        }
        guard let data = sounds[name], let p = try? AVAudioPlayer(data: data) else { report?("Sound \(name) could not be loaded"); return nil }
        p.volume = Float(volume); p.prepareToPlay()
        live = live.filter { player in player.isPlaying || scheduled.contains { $0 === player } }
        live.append(p)
        return p
    }
    /// A sound now.
    static func play(_ name: String) {
        guard let p = make(name) else { return }
        if !p.play() { report?("Sound \(name) was not accepted by the audio output") }
    }
    /// Sounds at exact moments from now (seconds), on the audio clock of the Mac. They share one start time, so they are as far apart as asked.
    /// cancelScheduled() takes back the ones not yet heard.
    static func schedule(_ list: [(String, Double)]) {
        cancelScheduled()
        let made = list.compactMap { name, delay in make(name).map { (player: $0, name: name, delay: delay) } }
        guard let first = made.first else { return }
        scheduled = made.map { $0.player }
        let base = first.player.deviceCurrentTime + lead
        for item in made where !item.player.play(atTime: base + item.delay) {
            report?("Sound \(item.name) was not accepted by the audio output")
        }
    }
    static func cancelScheduled() {
        for p in scheduled { p.stop() }
        scheduled = []
    }
    /// A silent sound that loops while a workout runs, so the output of the Mac (a Bluetooth speaker above all) does not go to sleep and swallow the start of the next sound.
    static func holdOutputAwake(_ on: Bool) {
        guard on else { silence?.stop(); silence = nil; return }
        guard silence == nil else { return }
        let rate = 8000
        var wav = Data()
        func put(_ text: String) { wav.append(contentsOf: Array(text.utf8)) }
        func put32(_ v: UInt32) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 4)) }
        func put16(_ v: UInt16) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 2)) }
        put("RIFF"); put32(UInt32(36 + rate)); put("WAVEfmt "); put32(16); put16(1); put16(1); put32(UInt32(rate)); put32(UInt32(rate)); put16(1); put16(8)
        put("data"); put32(UInt32(rate)); wav.append(Data(repeating: 128, count: rate))
        guard let p = try? AVAudioPlayer(data: wav) else { return }
        p.numberOfLoops = -1; p.volume = 1; p.play()
        silence = p
    }
    /// Four ticks, a second apart, then the change sound.
    static func preview() {
        for i in 0..<4 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i)) { play("ta") } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { play("taa") }
    }
}
