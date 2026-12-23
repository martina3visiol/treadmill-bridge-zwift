// Runs a list of blocks on the treadmill, following the distance actually covered.
// The belt never starts without an explicit call to begin(); every way out ends in a verified Stop.
import Foundation
import AppKit
import AVFoundation

enum RunState: Equatable {
    case idle
    case countdown(Int)
    case starting
    case running
    case pausing          // the belt is being stopped, the workout is kept
    case paused
    case resuming         // the belt is being started again
    case finishing
    case finished(String)
    case aborted(String)

    var active: Bool {
        switch self { case .countdown, .starting, .running, .pausing, .paused, .resuming, .finishing: return true; default: return false }
    }
    /// The states that show the big run screen.
    var showsGrid: Bool {
        switch self { case .running, .pausing, .paused, .resuming, .finishing: return true; default: return false }
    }
}

/// Where an interrupted workout stood, so it can be taken up again from there.
struct ResumePoint {
    var name: String
    var blocks: [Block]
    var blockIndex: Int
    var blockDone: Double      // metres or seconds into that interval
    var traveled: Double
    var elapsed: Double
}

final class WorkoutRunner: ObservableObject {
    @Published var state: RunState = .idle
    @Published var blockIndex = 0
    @Published var traveled = 0.0          // metres, integrated from the treadmill's speed
    @Published var elapsed = 0.0           // seconds with the belt running
    @Published var fraction = 0.0          // 0...1 overall progress
    @Published var blockLeft = ""          // what remains in the current block
    @Published var blockRemaining = 0.0    // seconds until the next interval (estimated for distance blocks)
    @Published var countingDown = false    // the last 4 s before an interval change
    @Published var fitFile: URL?           // the FIT recording of this run, once the belt has started
    @Published var pausedFromConsole = false
    @Published var manual = false                // no treadmill connected: the workout runs by the clock and you set the treadmill yourself
    @Published var resumeCountdown = 0           // seconds left in which you can press start on the treadmill yourself
    @Published var dataLost = false              // no treadmill packets for over 4 s while running: the belt is left alone
    @Published var commandWarning: String?       // the treadmill did not accept the last commands
    @Published var resumePoint: ResumePoint?     // set when a workout was cut short; cleared when a workout starts or ends normally
    @Published var workoutName = ""
    @Published var blocks: [Block] = []
    @Published var targetSpeed = 0.0
    @Published var targetIncline = 0.0

    private let link: TreadmillLink
    private var blockDone = 0.0            // metres or seconds into the current block, by its kind
    private var totalSeconds = 1.0
    private var sentSpeed = -1.0, sentIncline = -1.0
    private var failures = 0
    private var lastSample: Date?
    private var phaseStart = Date()
    private var stoppedSince: Date?
    private var timer: Timer?
    private var beeped: Set<Int> = [], beepBlock = -1
    private var startingPoint: ResumePoint?, baseTraveled = 0.0
    private var lastStep: Date?, lastGoodSpeed = 0.0, lostSince: Date?, lastRecover: Date?
    private var resumeStartSent = false, resumeStartOK = false
    private var appStartedBelt = false     // true when the app sent the start command, false when you started the treadmill yourself
    private var resumeAt: Date?            // after a pause the speed climbs gradually from 3 km/h
    private var fastTimer: Timer?
    private let recorder = FitRecorder()
    let free = FreeRun()                  // the free run: read-only, owns its own recording

    init(link: TreadmillLink) {
        self.link = link
        link.onSample = { [weak self] r, t in self?.tick(r, t) }
        free.note = { [weak link] m in link?.note(m) }
        free.resubscribe = { [weak link] in link?.resubscribe() }
        free.reconnect = { [weak link] in link?.forceReconnect(pause: 10) }
        free.onActiveChange = { [weak self] in self?.objectWillChange.send() }
        Cue.report = { [weak link] message in link?.note(message) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.second() }
        let f = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.fast() }
        RunLoop.main.add(f, forMode: .common); fastTimer = f
    }

    // MARK: start / stop
    /// The free run: only reads the treadmill, never sends a command. Needs the treadmill connected.
    func beginFreeRun() { guard !state.active, !free.active, link.connected else { return }; free.begin() }
    func begin(name: String, blocks list: [Block], from point: ResumePoint? = nil) {
        guard !state.active, !free.active else { return }
        guard !list.isEmpty, !(link.connected && link.reading.speed > 0) else {
            state = .aborted(list.isEmpty ? "The workout has no intervals." : "The belt is already moving."); return
        }
        manual = !link.connected
        workoutName = name; blocks = list
        totalSeconds = max(1, list.reduce(0) { $0 + $1.estimatedSeconds })
        fitFile = nil; traveled = 0; elapsed = 0; fraction = 0; blockDone = 0; beeped = []; beepBlock = -1; blockRemaining = 0; countingDown = false; blockLeft = ""; blockIndex = 0
        sentSpeed = -1; sentIncline = -1; failures = 0; stoppedSince = nil; resumeAt = nil; pausedFromConsole = false; dataLost = false; commandWarning = nil
        startingPoint = point; baseTraveled = point?.traveled ?? 0; resumePoint = nil
        phaseStart = Date(); state = .countdown(5)
        Cue.holdOutputAwake(true)
        // Five ticks a second apart and the long sound at 0, put on the audio clock now: they are exactly a second apart wherever the timers are.
        Cue.schedule([("ta", 0), ("ta", 1), ("ta", 2), ("ta", 3), ("ta", 4), ("taa", 5)])
    }

    /// The interval a workout is about to start with (the first one, or the one chosen to start from).
    var firstInterval: Int { startingPoint?.blockIndex ?? 0 }

    func stop(_ why: String = "Stopped.") { finish(aborted: true, why) }

    /// Jumps to the start of the next (+1) or previous (-1) interval; on the first interval "previous" starts it again.
    func skip(by delta: Int) {
        if delta > 0, blockIndex >= blocks.count - 1 { return }          // there is no next interval: finish with STOP
        jump(to: blockIndex + delta)
    }

    /// Moves to the start of an interval (0-based). Distance and time keep counting, only the position in the workout moves.
    /// Works while running or paused; when paused, the resume sends the new target.
    func jump(to index: Int) {
        guard state == .running || state == .paused, !blocks.isEmpty else { return }
        let target = min(max(index, 0), blocks.count - 1)
        blockIndex = target; blockDone = 0; stoppedSince = nil
        recorder.lap(now: Date(), distance: traveled - baseTraveled)
        Cue.play("taa")
        link.note("Moved to interval \(target + 1) of \(blocks.count)")
        plan()
        if state == .running { pump() }
    }

    /// Stops the belt and keeps the workout where it is. The time, the distance and the interval wait.
    func pause() {
        guard state == .running else { return }
        if manual { state = .paused; link.note("Paused (manual)"); return }
        state = .pausing; dataLost = false; pausedFromConsole = false; sentSpeed = -1; sentIncline = -1
        link.stopVerified { [weak self] ok in
            guard let self, self.state == .pausing else { return }
            if ok { self.state = .paused } else { self.finish(aborted: true, "Could not confirm the belt stopped.") }
        }
    }

    /// RESUME on the Mac: 5 seconds in which you can press start on the treadmill's own console. If the belt moves by itself,
    /// the app takes command and carries on. If it is still at rest after the 5 seconds, the app starts it (the console counts down first).
    func resume() {
        guard state == .paused, manual || (link.connected && link.reading.speed == 0) else { return }
        state = .resuming; phaseStart = Date(); resumeCountdown = 5; resumeStartSent = false; resumeStartOK = false
        failures = 0; stoppedSince = nil; sentSpeed = -1; sentIncline = -1
        link.note("Resume: 5 s to press start on the treadmill, then the app starts the belt itself")
        // A tick each second like the interval countdown; with no treadmill the long sound marks the moment the clock runs again.
        Cue.schedule([("ta", 1), ("ta", 2), ("ta", 3), ("ta", 4)] + (manual ? [("taa", 5)] : []))
    }

    private func finish(aborted: Bool, _ message: String) {
        Cue.cancelScheduled()
        Cue.holdOutputAwake(false)
        link.note((aborted ? "Workout ended early: " : "Workout ended: ") + message); dataLost = false
        switch state {
        case .finishing, .idle, .finished, .aborted: return
        default: break
        }
        switch state {      // a workout that was under way and is cut short can be taken up again from here
        case .running, .pausing, .paused, .resuming:
            resumePoint = aborted ? ResumePoint(name: workoutName, blocks: blocks, blockIndex: blockIndex, blockDone: blockDone, traveled: traveled, elapsed: elapsed) : nil
        default: break
        }
        if case .countdown = state { state = aborted ? .aborted(message) : .finished(message); return }   // nothing was sent yet
        if manual { state = aborted ? .aborted(message) : .finished(message); return }      // no belt to stop
        state = .finishing
        link.stopVerified { [weak self] ok in
            guard let self else { return }
            self.recorder.finish(now: Date(), distance: self.traveled - self.baseTraveled)
            let text = ok ? message : message + " Could not confirm the belt stopped: use Stop on the console."
            self.state = aborted ? .aborted(text) : .finished(text)
        }
    }

    // MARK: once a second
    private func second() {
        switch state {
        case .starting:
            if Date().timeIntervalSince(phaseStart) > 30 { finish(aborted: true, "The belt did not start. Is the treadmill awake?") }
        case .running:
            if !manual, let t = lastSample {       // no data is never a reason to stop the belt: warn, keep the clock going and reconnect
                let gap = Date().timeIntervalSince(t)
                if gap > 4, !dataLost {
                    dataLost = true; lostSince = t; lastRecover = nil
                    link.note("No treadmill data for 4 s: the belt is NOT stopped, the workout clock keeps going")
                    Cue.play("taa"); link.diagnose(); link.resubscribe()
                }
                if dataLost, gap > 8, lastRecover == nil || Date().timeIntervalSince(lastRecover!) > 30 {
                    lastRecover = Date(); link.note("Reconnecting to the treadmill (letting it go for 10 s first)…"); link.forceReconnect(pause: 10)
                }
            }
        default: break
        }
    }

    /// Seconds to the end of the current block, moved forward between treadmill packets so the clock is smooth.
    /// Distance blocks use the belt's current speed, so for them it is an estimate.
    private func remaining(now: Date) -> Double {
        guard blocks.indices.contains(blockIndex) else { return 0 }
        let b = blocks[blockIndex]
        let since = min(2, max(0, now.timeIntervalSince(lastStep ?? now)))
        let speed = (manual ? targetSpeed : (dataLost ? lastGoodSpeed : link.reading.speed)) / 3.6
        let done = blockDone + since * (b.timed ? 1 : speed)
        let left = max(0, length(b) - done)
        return b.timed ? left : left / max(0.3, speed)
    }

    /// Five times a second: the clock, the red blink flag, and one tick for each of 4, 3, 2, 1 s to go.
    /// A tick that was skipped (an estimate that jumped) is played as soon as it is noticed.
    private func fast() {
        switch state {
        case .countdown(let shown):
            // Counted from the moment Start was pressed, not from a timer that has been running since the app opened.
            let waited = Date().timeIntervalSince(phaseStart)
            let left = max(1, 5 - Int(waited))
            if left != shown { state = .countdown(left) }
            if waited >= 5 { if manual { enterManual() } else { launch() } }
            countingDown = false
            return
        case .resuming:
            resumeStep()
            countingDown = false
            return
        default: break
        }
        guard state == .running, blocks.indices.contains(blockIndex) else { countingDown = false; return }
        if manual {        // no treadmill: the planned speed moves the workout along
            let now = Date(), dt = max(0, min(1, now.timeIntervalSince(lastStep ?? now))); lastStep = now
            let v = targetSpeed / 3.6
            traveled += v * dt; elapsed += dt; blockDone += blocks[blockIndex].timed ? dt : v * dt
            if advanceBlocks(now) { finish(aborted: false, "Workout complete."); return }
            plan()
        }
        if dataLost {      // no packets: carry the position forward with the last known speed; no commands can be sent
            let now = Date(), dt = max(0, min(30, now.timeIntervalSince(lastStep ?? now))); lastStep = now      // the first step also covers the 4 s before the loss was noticed
            let v = lastGoodSpeed / 3.6
            traveled += v * dt
            if lastGoodSpeed > 0 { elapsed += dt; blockDone += blocks[blockIndex].timed ? dt : v * dt }
            if advanceBlocks(now) { finish(aborted: false, "Workout complete."); return }
            plan()
        }
        if beepBlock != blockIndex { beepBlock = blockIndex; beeped = [] }
        let r = remaining(now: Date())
        blockRemaining = r
        let hasNext = blockIndex < blocks.count - 1
        countingDown = hasNext && r <= 4 && r > 0
        guard hasNext, r <= 4 else { return }
        if let k = [4, 3, 2, 1].first(where: { !beeped.contains($0) && r <= Double($0) }) { beeped.insert(k); Cue.play("ta") }
    }

    /// The 5 seconds of a resume, five times a second. The sounds were put on the audio clock when the resume began (see resume()).
    private func resumeStep() {
        let waited = Date().timeIntervalSince(phaseStart)
        let left = max(0, 5 - Int(waited))
        resumeCountdown = left
        if manual {      // nothing to start: the clock runs again when the 5 seconds are over
            if waited >= 5 { state = .running; lastStep = Date(); resumeCountdown = 0; plan() }
            return
        }
        if waited >= 5, !resumeStartSent {
            resumeStartSent = true
            link.requestControl { [weak self] ok in
                guard let self, self.state == .resuming else { return }
                guard ok else { self.finish(aborted: true, "The treadmill refused control."); return }
                self.link.startBelt { ok in
                    guard self.state == .resuming else { return }
                    if ok { self.resumeStartOK = true } else { self.finish(aborted: true, "The treadmill refused to restart.") }
                }
            }
        }
        if waited > 25 {
            // The treadmill accepted the start but sends nothing: do not end the workout for missing data. Go on by the clock and keep reconnecting.
            if resumeStartOK, (lastSample ?? .distantPast) < phaseStart {
                link.note("The treadmill accepted the start but sends no data: the workout goes on by the clock while the app reconnects")
                state = .running; lastStep = Date(); resumeCountdown = 0
                dataLost = true; lostSince = Date(); lastRecover = nil
                Cue.play("taa")
                return
            }
            finish(aborted: true, "The belt did not restart.")
        }
    }

    private func launch() {
        state = .starting; phaseStart = Date(); appStartedBelt = false
        attemptStart()
    }
    /// Asks for control and starts the belt. A treadmill that is asleep may refuse at first: try again every 2 s until the timeout.
    private func attemptStart() {
        guard state == .starting, link.reading.speed == 0 else { return }
        link.requestControl { [weak self] ok in
            guard let self, self.state == .starting else { return }
            guard ok else { self.retryStart("The treadmill did not give control"); return }
            self.link.startBelt { ok in
                guard self.state == .starting else { return }
                if ok { self.appStartedBelt = true } else { self.retryStart("The treadmill refused to start") }
            }
        }
    }
    private func retryStart(_ why: String) {
        link.note(why + ": trying again")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.attemptStart() }
    }

    // MARK: every treadmill packet
    private func tick(_ r: Reading, _ now: Date) {
        if free.active { free.tick(r, now); return }
        if manual { return }
        switch state {
        case .countdown, .starting:
            // The belt moves: the app started it, or you did (the treadmill was asleep and you woke it during the countdown).
            if r.speed > 0 { Cue.cancelScheduled(); enterRunning(now) }
        case .resuming:
            if r.speed > 0 {
                Cue.cancelScheduled()       // you pressed start on the console yourself
                state = .running; lastSample = now; lastStep = now; stoppedSince = nil; resumeCountdown = 0
                resumeAt = resumeStartSent ? now : nil      // the app started the belt: climb back gradually; you started it: the treadmill ramps itself
                plan()
                link.requestControl { [weak self] _ in self?.pump() }     // take command of the treadmill again
            }
        case .pausing, .paused:
            recorder.add(now: now, distance: traveled - baseTraveled, speed: r.speed, incline: r.incline, heartRate: r.heartRate)   // keeps the recording continuous
            // The belt moves again without the app asking (resumed from the console): carry on with the workout.
            if state == .paused, r.speed > 0 {
                state = .running; lastSample = now; lastStep = now; stoppedSince = nil; pausedFromConsole = false
                if sentSpeed < 0 { resumeAt = now }      // the app had stopped the belt itself: climb back gradually
                plan(); pump()
            }
        case .running:
            if dataLost {
                dataLost = false
                link.note(String(format: "Treadmill data is back after %.0f s", now.timeIntervalSince(lostSince ?? now)))
                if link.needsControl { link.requestControl { _ in } }
            }
            lastGoodSpeed = r.speed
            let dt = min(2, now.timeIntervalSince(lastStep ?? now)); lastSample = now; lastStep = now
            traveled += r.speed / 3.6 * dt
            if r.speed > 0 { elapsed += dt }          // the clock only runs while the belt moves
            recorder.add(now: now, distance: traveled - baseTraveled, speed: r.speed, incline: r.incline, heartRate: r.heartRate)
            if r.speed > 0 { blockDone += blocks[blockIndex].timed ? dt : r.speed / 3.6 * dt }
            if advanceBlocks(now) { finish(aborted: false, "Workout complete."); return }
            if r.speed == 0 {
                let since = stoppedSince ?? now; stoppedSince = since
                if now.timeIntervalSince(since) > 3 {     // paused (or stopped) on the console: keep the workout and wait
                    stoppedSince = nil; pausedFromConsole = true; state = .paused; return
                }
            } else { stoppedSince = nil }
            plan(); pump()
        default: break
        }
    }

    /// Moves to the next interval(s) when the current one is done. True when the whole workout is over.
    private func advanceBlocks(_ now: Date) -> Bool {
        while blockIndex < blocks.count, blockDone >= length(blocks[blockIndex]) {
            blockDone -= length(blocks[blockIndex]); blockIndex += 1
            recorder.lap(now: now, distance: traveled - baseTraveled)
            Cue.play("taa")
        }
        if blockIndex >= blocks.count { blockIndex = blocks.count - 1; fraction = 1; return true }
        return false
    }

    /// Start without a treadmill: the clock runs from now. No commands, no recording.
    private func enterManual() {
        let now = Date()
        state = .running; lastStep = now; lastSample = nil
        traveled = startingPoint?.traveled ?? 0; elapsed = startingPoint?.elapsed ?? 0
        blockDone = startingPoint?.blockDone ?? 0; blockIndex = startingPoint?.blockIndex ?? 0
        resumeAt = nil; stoppedSince = nil; plan()
        link.note("Started without a treadmill: the workout runs by the clock")
    }

    private func enterRunning(_ now: Date) {
        state = .running
        recorder.begin(name: workoutName + (startingPoint != nil ? " (continued)" : ""), at: now); fitFile = recorder.url
        lastSample = now; lastStep = now
        traveled = startingPoint?.traveled ?? 0; elapsed = startingPoint?.elapsed ?? 0
        blockDone = startingPoint?.blockDone ?? 0; blockIndex = startingPoint?.blockIndex ?? 0
        resumeAt = appStartedBelt ? now : nil          // the app started the belt: climb gradually from 3 km/h; you started it: the treadmill ramps itself
        stoppedSince = nil; plan()
        link.note(appStartedBelt ? "The belt started" : "You started the belt: the app follows")
        link.requestControl { [weak self] _ in self?.pump() }     // take command
    }

    private func length(_ b: Block) -> Double { b.timed ? b.duration : b.distance }

    /// Speed/incline for the position inside the current block, and the progress numbers.
    private func plan() {
        let b = blocks[blockIndex]
        let p = min(1, max(0, blockDone / length(b)))
        let v = b.startSpeed + (b.endSpeed - b.startSpeed) * p
        targetSpeed = (v * 10).rounded() / 10
        targetIncline = b.incline
        if let t = resumeAt {      // after a pause: 3 km/h and then +1 km/h every second, up to the target
            let cap = 3.0 + Date().timeIntervalSince(t)
            if cap >= targetSpeed { resumeAt = nil } else { targetSpeed = max(Limits.minSpeed, (cap * 10).rounded() / 10) }
        }
        let left = max(0, length(b) - blockDone)
        blockLeft = b.timed ? String(format: "%d:%02d left", Int(left) / 60, Int(left) % 60) : String(format: "%.0f m left", left)
        let before = blocks[..<blockIndex].reduce(0) { $0 + $1.estimatedSeconds }
        fraction = min(1, (before + b.estimatedSeconds * p) / totalSeconds)
    }

    /// One command at a time: first the incline when it changes, then the speed.
    private func pump() {
        guard !manual, state == .running, link.canSend else { return }
        if Limits.hasIncline, abs(targetIncline - sentIncline) >= 0.05 {
            let want = targetIncline
            link.setIncline(want) { [weak self] ok in self?.sent(ok) { self?.sentIncline = want } }
        } else if abs(targetSpeed - sentSpeed) >= 0.1 {
            let want = targetSpeed
            link.setSpeed(want) { [weak self] ok in self?.sent(ok) { self?.sentSpeed = want } }
        }
    }
    private func sent(_ ok: Bool, _ apply: () -> Void) {
        if ok { failures = 0; if commandWarning != nil { commandWarning = nil }; apply() }
        else {
            failures = min(failures + 1, 3)
            if failures >= 3, commandWarning == nil { commandWarning = "The treadmill is not accepting commands"; link.note("The treadmill is not accepting commands: the belt is NOT stopped") }
        }
    }
}
