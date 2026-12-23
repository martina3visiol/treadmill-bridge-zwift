import AppKit
import SwiftUI

let sharedLink = TreadmillLink()
let sharedRunner = WorkoutRunner(link: sharedLink)

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) { FitRecorder.prepare() }

    // Closing the app while a workout runs stops the belt first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard sharedRunner.state.active else { return .terminateNow }
        sharedRunner.stop("The app was closed.")
        let deadline = Date().addingTimeInterval(20)
        let t = Timer(timeInterval: 0.3, repeats: true) { t in
            if !sharedRunner.state.active || Date() > deadline { t.invalidate(); NSApp.reply(toApplicationShouldTerminate: true) }
        }
        RunLoop.main.add(t, forMode: .common)   // the default mode does not run while macOS waits for the reply
        return .terminateLater
    }
}

@main
struct TreadmillBridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    init() { SegmentDisplay.register() }
    var body: some Scene {
        WindowGroup("Treadmill Bridge") {
            ContentView(link: sharedLink, runner: sharedRunner).frame(minWidth: 1040, minHeight: 720)
        }
    }
}

struct Plan {
    var workout: PlannedWorkout
    var blocks: [Block]?
    var problem: String?
}

final class ViewModel: ObservableObject {
    @Published var plans: [Plan] = []
    @Published var selected: Int? { didSet { picked = nil; expanded = [] } }
    @Published var expanded: Set<Int> = []      // repeated groups opened in the table
    @Published var picked: Int? { didSet { startAt = (picked ?? 0) + 1 } }     // the interval clicked in the table, nil = from the beginning
    @Published var startAt = 1                 // interval to start from, 1 = the beginning
    @Published var loadMessage = ""
    @Published var loading = false
    @Published var showSettings = false
    @Published var hover: Int?                 // the interval under the pointer in the table
    @Published var editor: EditorModel?        // the editor, when it is open
    @Published var showLog = false
    @Published var showTreadmills = false      // the treadmill pill is open
    @Published var confirmDisconnect = false
}

final class SettingsModel: ObservableObject {
    @Published var athlete = Credentials.athleteId
    @Published var key = ""
    let hasKey = !Credentials.apiKey.isEmpty
    @Published var volume = Cue.volume { didSet { Cue.volume = volume } }
    @Published var units = Units.current { didSet { Units.current = units } }
}

struct ContentView: View {
    @ObservedObject var link: TreadmillLink
    @ObservedObject var runner: WorkoutRunner
    @StateObject private var vm = ViewModel()
    @StateObject private var gate = ActionGate()
    private var plans: [Plan] { vm.plans }
    private var selected: Int? { get { vm.selected } nonmutating set { vm.selected = newValue } }
    private var loadMessage: String { vm.loadMessage }
    private var loading: Bool { vm.loading }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if runner.free.active { FreeRunView(free: runner.free, onClose: { runner.free.close() }) }
            else if runner.state.active || isDone { runPanel }
            else if let ed = vm.editor { WorkoutEditorView(model: ed, taken: plans.map { $0.workout.name }, onRun: { runEditor(ed) }, onClose: { vm.editor = nil }, onSaved: { Task { await load() } }) }
            else { workoutPanel }
            Spacer(minLength: 0)
            if vm.showLog {
                ScrollView { Text(link.messages.suffix(40).joined(separator: "\n")).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(height: 110).padding(8).background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.3)))
            }
        }
        .padding(18)
        .overlay { if let a = gate.action { ActionOverlay(gate: gate, title: gateTitle(a), color: gateColor(a)) } }
        .onAppear {
            gate.currentInterval = { runner.blockIndex }
            gate.lastInterval = { max(0, runner.blocks.count - 1) }
            gate.perform = { a in
                switch a {
                case .stop: runner.stop()
                case .pause: runner.pause()
                case .resume: runner.resume()
                case .skip(let t): runner.jump(to: t)
                }
            }
        }
        .onChange(of: runner.state.active) { active in if !active { gate.cancel() } }
        .sheet(isPresented: Binding(get: { link.setupFor != nil }, set: { if !$0 { link.setupFor = nil } })) {
            if let id = link.setupFor { TreadmillSetupView(link: link, id: id) }
        }
        .onChange(of: link.limitsVersion) { _ in
            vm.plans = vm.plans.map { makePlan($0.workout) }
            if vm.selected.map({ vm.plans[$0].blocks == nil }) ?? true { vm.selected = vm.plans.firstIndex { $0.blocks != nil } }
        }
        .sheet(isPresented: $vm.showSettings) { SettingsView(done: { vm.showSettings = false; Task { await load() } }) }
        .task { await load() }
    }

    private var isDone: Bool { if case .finished = runner.state { return true }; if case .aborted = runner.state { return true }; return false }

    // MARK: header and live numbers
    private var header: some View {
        HStack(spacing: 8) {
            pill("Bluetooth", link.bluetoothOn)
            pill("Zwift", link.zwiftSubscribers > 0)
            treadmillPill
            Spacer()
            Button("Settings") { vm.showSettings = true }
            Menu {
                Button("Preset workouts") { loadPresets() }.disabled(runner.state.active)
                Button(vm.showLog ? "Hide the log" : "Show the log") { vm.showLog.toggle() }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize()
        }
        .alert("Disconnect from \(link.currentName)?", isPresented: $vm.confirmDisconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect") { link.disconnectOnPurpose() }
        } message: { Text("The treadmill becomes visible to your phone again. Zwift gets no data until you connect.") }
    }
    private var beltMoving: Bool { link.connected && link.reading.speed > 0 }
    /// Dot, name, what the treadmill is doing and an arrow; clicking opens the list of treadmills and their actions.
    private var treadmillPill: some View {
        Button { vm.showTreadmills.toggle() } label: {
            HStack(spacing: 6) {
                Circle().fill(link.connected ? Color.green : (link.parked ? Color.orange : Color.red)).frame(width: 9, height: 9)
                Text(link.currentName).font(.callout)
                if link.connected { Text(String(format: "%.1f %@ · %.1f %%", Units.current.speed(link.reading.speed), Units.current.speedLabel, link.reading.incline)).font(.caption).foregroundColor(.secondary) }
                else if link.parked { Text("Disconnected").font(.callout).foregroundColor(.secondary) }
                Image(systemName: vm.showTreadmills ? "chevron.up" : "chevron.down").font(.system(size: 8)).foregroundColor(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(Color.gray.opacity(0.15)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(runner.state.active || runner.free.active)
        .popover(isPresented: $vm.showTreadmills, arrowEdge: .bottom) { treadmillList }
    }
    private func listRow<C: View>(_ enabled: Bool = true, _ action: @escaping () -> Void, @ViewBuilder _ label: () -> C) -> some View {
        Button(action: action) { label().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 4).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(!enabled)
    }
    private var treadmillList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(link.choices) { d in
                listRow(!beltMoving || d.id == link.selectedID, { link.choose(d.id) }) {
                    Text((d.id == link.selectedID ? "✓ " : "    ") + link.name(for: d.id) + (d.rssi == 0 ? " (not in range)" : ""))
                }
            }
            if link.choices.isEmpty { Text("No treadmill found yet").foregroundColor(.secondary).padding(.horizontal, 10).padding(.vertical, 4) }
            Divider().padding(.vertical, 2)
            listRow(link.connected, { vm.showTreadmills = false; link.setupFor = link.selectedID }) { Text("Name and limits…") }
            if link.parked {
                listRow(true, { vm.showTreadmills = false; link.connectNow() }) { Text("Connect") }
            } else {
                listRow(link.connected && !beltMoving, { vm.showTreadmills = false; vm.confirmDisconnect = true }) {
                    HStack { Text("Disconnect…"); Spacer(); if beltMoving { Text("Stop the belt first").font(.caption).foregroundColor(.orange) } }
                }
            }
        }
        .padding(6).frame(minWidth: 280)
    }
    private func pill(_ title: String, _ on: Bool) -> some View {
        HStack(spacing: 5) { Circle().fill(on ? Color.green : Color.red).frame(width: 9, height: 9); Text(title).font(.callout) }
            .padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(Color.gray.opacity(0.15)))
    }
    private var metrics: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !link.limitsText.isEmpty { Text("Limits: " + link.limitsText).font(.caption).foregroundColor(.secondary) }
            metricRow
        }
    }
    private var metricRow: some View {
        HStack(spacing: 22) {
            metric("Speed", String(format: "%.1f", link.reading.speed), "km/h")
            metric("Incline", String(format: "%.1f", link.reading.incline), "%")
            metric("Distance", String(format: "%.2f", Double(link.reading.distance) / 1000), "km")
            metric("Heart rate", link.reading.heartRate > 0 ? "\(link.reading.heartRate)" : "—", "bpm")
        }
    }
    private func metric(_ t: String, _ v: String, _ u: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.caption).foregroundColor(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) { Text(v).font(.system(size: 30, weight: .semibold, design: .rounded)); Text(u).font(.caption).foregroundColor(.secondary) }
        }
    }

    // MARK: choosing a workout
    private var workoutPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if runner.resumePoint != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Interrupted: " + (runner.resumePoint?.name ?? "")).font(.headline)
                    continueButton
                }.padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Color.green.opacity(0.12)))
            }
            if !loadMessage.isEmpty { Text(loadMessage).font(.callout).foregroundColor(.secondary) }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("TODAY'S WORKOUTS").font(.system(size: 11, weight: .semibold)).tracking(1.2).foregroundColor(.secondary)
                        Spacer()
                        if loading { ProgressView().controlSize(.small) }
                        else { Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }.help("Refresh") }
                        Button { vm.editor = EditorModel(name: "New workout", text: newWorkoutTemplate, isNew: true) } label: { Image(systemName: "plus") }.help("New workout")
                    }
                    Button { runner.beginFreeRun() } label: { Label("Free run", systemImage: "figure.run").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).controlSize(.large).disabled(!link.connected)
                        .help(link.connected ? "Only reads the treadmill and records: it sends nothing to it" : "Connect the treadmill first")
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(plans.indices.filter { !plans[$0].workout.id.hasPrefix("local:") }, id: \.self) { i in
                                WorkoutCard(name: plans[i].workout.name, blocks: plans[i].blocks, problem: plans[i].problem, selected: selected == i)
                                    .onTapGesture { vm.selected = i }
                            }
                            let mine = plans.indices.filter { plans[$0].workout.id.hasPrefix("local:") }
                            if !mine.isEmpty {
                                HStack { Text("ON THIS MAC").font(.system(size: 11, weight: .semibold)).tracking(1.2).foregroundColor(.secondary); Spacer() }.padding(.top, 8)
                                ForEach(mine, id: \.self) { i in
                                    WorkoutCard(name: plans[i].workout.name, blocks: plans[i].blocks, problem: plans[i].problem, selected: selected == i)
                                        .onTapGesture { vm.selected = i }
                                }
                            }
                        }
                    }
                }.frame(width: 260)
                if let i = selected, let blocks = plans[i].blocks {
                    WorkoutDetail(name: plans[i].workout.name, blocks: blocks, picked: vm.picked, hover: vm.hover,
                                  onPick: { vm.picked = (vm.picked == $0) ? nil : $0 }, onHover: { vm.hover = $0 },
                                  onEdit: { vm.editor = EditorModel(name: plans[i].workout.name, text: plans[i].workout.description.isEmpty ? workoutText(from: blocks) : plans[i].workout.description, isNew: false,
                                                           eventId: plans[i].workout.id.hasPrefix("preset") || plans[i].workout.id.hasPrefix("local:") ? nil : plans[i].workout.id,
                                                           localFile: plans[i].workout.id.hasPrefix("local:") ? String(plans[i].workout.id.dropFirst(6)) : nil) },
                                  trailing: AnyView(startButton(name: plans[i].workout.name, blocks: blocks)),
                                  status: AnyView(modeLine(blocks)),
                                  expanded: vm.expanded, onToggle: { if !vm.expanded.insert($0).inserted { vm.expanded.remove($0) } })
                        .frame(maxWidth: .infinity)
                } else {
                    Text("Choose a workout").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func startButton(name: String, blocks: [Block]) -> some View {
        Button {
            let from = min(max(1, vm.startAt), blocks.count)
            let point = from > 1 ? ResumePoint(name: name, blocks: blocks, blockIndex: from - 1, blockDone: 0, traveled: 0, elapsed: 0) : nil
            runner.begin(name: name, blocks: blocks, from: point)
        } label: { ActionLabel(title: "Start", icon: "play.fill") }
        .buttonStyle(.borderedProminent).tint(.green).keyboardShortcut(.defaultAction)
        .disabled(link.connected && link.reading.speed > 0)
    }

    /// Under the title: what happens when Start is pressed, and what this treadmill cannot do of the workout.
    private func modeLine(_ blocks: [Block]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if link.connected {
                (Text("\(link.currentName) connected").bold() + Text(link.reading.speed > 0 ? ": the belt is moving, stop it first." : ": the app sets speed and incline.")).foregroundColor(.secondary)
                if let note = limitNote(blocks, from: min(max(0, vm.startAt - 1), blocks.count - 1)) { Text(note).foregroundColor(.orange) }
            } else {
                (Text("No treadmill connected").bold() + Text(": the workout runs by the clock, you set the treadmill yourself.")).foregroundColor(.secondary)
            }
            if vm.picked != nil {
                HStack(spacing: 8) {
                    Text("Starting from interval \(vm.startAt)").bold().foregroundColor(.green)
                    Button("From the beginning") { vm.picked = nil }.buttonStyle(.link)
                }
            }
        }.font(.callout)
    }

    /// Runs the text as it is now, without writing anything to Intervals.
    private func runEditor(_ ed: EditorModel) {
        let blocks = ed.parsed.blocks
        guard !blocks.isEmpty, !ed.parsed.hasErrors else { return }
        let from = min(max(1, (ed.picked ?? 0) + 1), blocks.count)
        let point = from > 1 ? ResumePoint(name: ed.name, blocks: blocks, blockIndex: from - 1, blockDone: 0, traveled: 0, elapsed: 0) : nil
        vm.editor = nil
        runner.begin(name: ed.name, blocks: blocks, from: point)
    }
    private var startHint: String {
        if !link.connected { return "No treadmill connected: the workout runs by the clock and you set the treadmill yourself." }
        if link.reading.speed > 0 { return "The belt is moving: stop it first." }
        return "Starts a 5 s countdown, then the belt starts by itself."
    }

    // MARK: while running or just finished
    private var runPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch runner.state {
            case .running, .pausing, .paused, .resuming, .finishing:
                runGrid
            default:
                Text(runner.workoutName).font(.headline)
                switch runner.state {
                case .countdown(let n):
                    if runner.blocks.indices.contains(runner.firstInterval) {      // what to set for the first interval, while the 5 seconds run
                        NextPreviewCell(p: nextPreview(runner.blocks[runner.firstInterval], number: runner.firstInterval + 1), countdown: clock(n))
                            .frame(height: 330)
                    }
                    Text(runner.manual ? "No treadmill connected: set the treadmill yourself. The clock starts when the countdown ends." : "Stand on the side rails. If the treadmill is asleep, wake it and press start now: if it starts, the app follows.").foregroundColor(.secondary)
                    Text("Press Stop to cancel.").foregroundColor(.secondary)
                case .starting: Text("Starting the belt…").font(.title2)
                case .finished(let m): Label(m, systemImage: "checkmark.circle.fill").foregroundColor(.green).font(.title3)
                case .aborted(let m):
                    Label(m, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange).font(.title3)
                    continueButton
                default: EmptyView()
                }
            }
            if let f = runner.fitFile, !runner.state.active {
                HStack {
                    Label("FIT saved: " + f.lastPathComponent, systemImage: "doc.fill").font(.callout).foregroundColor(.secondary)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.controlSize(.small)
                }
            }
            if runner.state.active {
                let still = runner.manual ? runner.state == .paused : link.reading.speed == 0          // red and orange only while the belt is at rest, grey while it moves
                let paused = runner.state == .paused
                let canAct = runner.state == .running || runner.state == .paused
                HStack(spacing: 6) {
                    Button { runner.state.showsGrid ? gate.request(.stop) : runner.stop() } label: { Text("STOP").font(.title.bold()).frame(maxWidth: .infinity, minHeight: 54) }
                        .buttonStyle(.borderedProminent).tint(still ? .red : .gray)
                    if runner.state.showsGrid {
                        Button { if paused { runner.resume() } else { gate.request(.pause) } } label: { Text(paused ? "RESUME" : "PAUSE").font(.title.bold()).frame(maxWidth: .infinity, minHeight: 54) }
                            .buttonStyle(.borderedProminent).tint(still ? .orange : .gray).disabled(!canAct)
                        HStack(spacing: 6) {      // together as wide as the interval cell above
                            Button { gate.skip(by: -1) } label: { Chevrons(forward: false).stroke(style: StrokeStyle(lineWidth: 3, lineJoin: .round)).frame(width: 44, height: 24).frame(maxWidth: .infinity, minHeight: 54) }
                                .buttonStyle(.borderedProminent).tint(.gray).disabled(!canAct).help("Previous interval")
                            Button { gate.skip(by: 1) } label: { Chevrons(forward: true).stroke(style: StrokeStyle(lineWidth: 3, lineJoin: .round)).frame(width: 44, height: 24).frame(maxWidth: .infinity, minHeight: 54) }
                                .buttonStyle(.borderedProminent).tint(.gray).disabled(!canAct).help("Next interval")
                        }.frame(maxWidth: .infinity)
                    }
                }
                // Esc: undo while the overlay is open, otherwise the same as the STOP button
                Button("") { if gate.isOpen { gate.cancel() } else if runner.state.showsGrid { gate.request(.stop) } else { runner.stop() } }
                    .keyboardShortcut(.escape, modifiers: []).opacity(0).frame(width: 0, height: 0)
                if !runner.state.showsGrid { Text("The Stop on the treadmill console always works too.").font(.caption).foregroundColor(.secondary) }
            } else {
                Button("Back to workouts") { runner.state = .idle }
            }
        }
    }

    /// Offered after a workout was cut short: takes it up again from the interval where it stopped.
    @ViewBuilder private var continueButton: some View {
        if let p = runner.resumePoint {
            let b = p.blocks.indices.contains(p.blockIndex) ? p.blocks[p.blockIndex] : nil
            let left = b.map { max(0, ($0.timed ? $0.duration : $0.distance) - p.blockDone) } ?? 0
            HStack {
                Button { runner.begin(name: p.name, blocks: p.blocks, from: p) } label: {
                    Text("Continue from interval \(p.blockIndex + 1) of \(p.blocks.count)" + (b.map { $0.timed ? String(format: " (%d:%02d left)", Int(left) / 60, Int(left) % 60) : String(format: " (%.0f m left)", left) } ?? ""))
                }.buttonStyle(.borderedProminent).tint(.green).disabled(link.connected && link.reading.speed > 0)
                Button("Discard") { runner.resumePoint = nil }
            }
            Text("The belt restarts after the console's countdown, then the speed climbs back gradually. This part is saved in a second FIT file.").font(.caption).foregroundColor(.secondary)
        }
    }

    /// Three rows of 25 % / 50 % / 25 %: totals, the interval countdown, and the live belt values.
    private var runGrid: some View {
        let next = runner.blocks.indices.contains(runner.blockIndex + 1) ? runner.blocks[runner.blockIndex + 1] : nil
        let now = runner.blocks.indices.contains(runner.blockIndex) ? runner.blocks[runner.blockIndex] : nil
        let secs = Int(runner.blockRemaining.rounded(.up))
        let speed = runner.manual ? runner.targetSpeed : link.reading.speed
        let u = Units.current
        // the last 5 seconds of an interval that has a next one: show what to set
        let preview: NextPreviewData? = (runner.state == .running && !runner.dataLost && runner.blockRemaining > 0 && runner.blockRemaining <= 5)
            ? next.map { nextPreview($0, number: runner.blockIndex + 2) } : nil
        return VStack(spacing: 6) {
            HStack {
                Text(runner.workoutName).font(.headline)
                if let w = runner.commandWarning { Text("⚠︎ " + w).foregroundColor(.orange) }
                Spacer(); Text(status).foregroundColor(.orange)
            }
            SegmentBar(fraction: runner.fraction)
            GeometryReader { g in
                let gap: CGFloat = 16
                let h = g.size.height - 2 * gap      // the two gaps between the rows
                VStack(spacing: gap) {
                    HStack(spacing: 6) {
                        cell("SPEED", String(format: "%.1f", u.speed(speed)), u.speedLabel)
                        cell("INCLINE", String(format: "%.1f", runner.manual ? runner.targetIncline : link.reading.incline), "%")
                        cell("PACE", speed >= 0.5 ? clock(Int(u.paceSeconds(speed).rounded())) : "—", u.paceLabel)
                    }.frame(height: h * 0.25)
                    centerCell(warning: runner.dataLost, label: now.map { String(format: "%@ · %.1f %@ · %.1f%%", $0.name, u.speed(runner.targetSpeed), u.speedLabel, runner.targetIncline) } ?? "",
                               time: clock(secs),
                               hint: next.map { String(format: "next: %.1f %@ · %.1f%%", u.speed($0.startSpeed), u.speedLabel, $0.incline) } ?? "last interval",
                               preview: preview,
                               red: runner.countingDown && Int(runner.blockRemaining * 2) % 2 == 0)
                        .frame(height: h * 0.50)
                    HStack(spacing: 6) {
                        cell("DISTANCE", String(format: "%.2f", u.distance(runner.traveled / 1000)), u.distanceLabel)
                        cell("TIME", clock(Int(runner.elapsed)), "")
                        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                            let blink = Int(ctx.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                            cell("INTERVAL", "\((gate.skipTarget ?? runner.blockIndex) + 1)", "", second: "\(runner.blocks.count)",
                                 firstColor: gate.skipTarget != nil ? (blink ? .orange : .orange.opacity(0.2)) : .red)
                        }
                    }.frame(height: h * 0.25)
                }
            }
        }
    }
    private func gateTitle(_ a: GateAction) -> String {
        switch a {
        case .stop: return "Stopping the belt"
        case .pause: return "Pausing"
        case .resume: return "Restarting the belt"
        case .skip(let t): let d = t - runner.blockIndex; return "Skip to interval \(t + 1) (\(d > 0 ? "+" : "")\(d))"
        }
    }
    private func gateColor(_ a: GateAction) -> Color {
        switch a { case .stop: return .red; case .pause: return .orange; case .resume: return .green; case .skip: return .cyan }
    }
    private var status: String {
        switch runner.state {
        case .pausing: return "Pausing…"
        case .paused: return runner.pausedFromConsole ? "Paused from the console: press start there or Resume here" : "Paused"
        case .resuming: return runner.resumeCountdown > 0 ? "Press start on the treadmill now · \(runner.resumeCountdown)" : "Restarting the belt…"
        case .finishing: return "Stopping the belt…"
        default: return ""
        }
    }
    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
    private func cell(_ label: String, _ value: String, _ unit: String, second: String? = nil, firstColor: Color = .red) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(label).font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                if !unit.isEmpty { Text(unit).font(.caption2).foregroundColor(.secondary) }
                Spacer(minLength: 0)
            }
            Group {
                if let second { SegmentPair(first: value, second: second, firstColor: firstColor) } else { SegmentDisplay(text: value, color: .white) }
            }.padding(.bottom, 2)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
    }
    private func centerCell(warning: Bool, label: String, time: String, hint: String, preview: NextPreviewData?, red: Bool) -> some View {
        if warning {
            let on = Int(Date().timeIntervalSinceReferenceDate * 2) % 2 == 0
            return AnyView(VStack(spacing: 4) {
                Text("NO TREADMILL DATA · reconnecting…").font(.callout.weight(.semibold)).foregroundColor(.orange)
                Text("NO DATA").font(.system(size: 110, weight: .black, design: .rounded)).minimumScaleFactor(0.2).lineLimit(1).foregroundColor(on ? .orange : .orange.opacity(0.25))
                Text("The belt keeps going and the workout clock too. Use PAUSE or the console to stop it.").font(.callout).foregroundColor(.secondary)
            }
            .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(on ? 0.22 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange, lineWidth: 2)))
        }
        if let preview { return AnyView(NextPreviewCell(p: preview, countdown: time)) }
        return AnyView(centerCellNormal(label: label, time: time, hint: hint, red: red))
    }
    /// What the next interval asks for: its length, its time (worked out from the pace when the workout gives only the other) and its pace.
    private func nextPreview(_ b: Block, number: Int) -> NextPreviewData {
        let u = Units.current
        let avg = (b.startSpeed + b.endSpeed) / 2
        let meters = b.timed ? b.duration * avg / 3.6 : b.distance
        let secs = b.estimatedSeconds
        let length = u == .km ? (meters >= 1000 ? String(format: "%.2f km", meters / 1000) : String(format: "%.0f m", meters))
                              : String(format: "%.2f mi", meters / 1000 / Units.mile)
        let ramp = abs(b.startSpeed - b.endSpeed) >= 0.05
        return NextPreviewData(number: number, total: runner.blocks.count,
                               speed: String(format: "%.1f", u.speed(b.startSpeed)), speedNote: ramp ? String(format: "→ %.1f", u.speed(b.endSpeed)) : nil,
                               incline: String(format: "%.1f", b.incline),
                               length: length, time: clock(Int(secs.rounded())), pace: clock(Int(u.paceSeconds(b.startSpeed).rounded())),
                               speedUnit: u.speedLabel, paceUnit: u.paceLabel)
    }
    private func centerCellNormal(label: String, time: String, hint: String, red: Bool) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.caption).foregroundColor(.secondary).lineLimit(1)
            SegmentDisplay(text: time, color: red ? .red : .white).padding(.vertical, 8)
            Text(hint).font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(red ? Color.red.opacity(0.30) : Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(red ? Color.red : Color.green, lineWidth: 2))
    }

    // MARK: loading
    @MainActor private func load() async {
        vm.loading = true; defer { vm.loading = false }
        let mine = LocalWorkouts.all().map { PlannedWorkout(id: "local:" + $0.file, name: $0.name, type: "Run", steps: [], description: $0.text) }.map(makePlan)
        do {
            await Intervals.loadZones()
            let list = try await Intervals.workouts(on: Intervals.today())
            vm.plans = list.map(makePlan) + mine
            vm.loadMessage = list.isEmpty ? "No run workout planned for today." : ""
        } catch {
            vm.plans = mine
            vm.loadMessage = (error as? IntervalsError)?.description ?? error.localizedDescription
        }
        vm.selected = vm.plans.firstIndex { $0.blocks != nil }
    }
    private func makePlan(_ w: PlannedWorkout) -> Plan {
        if w.id.hasPrefix("local:") {      // a workout from this Mac: its text is read, as in the editor
            let p = parseWorkoutText(w.description)
            return p.hasErrors || p.blocks.isEmpty ? Plan(workout: w, blocks: nil, problem: p.issues.first.map { "Line \($0.line + 1): \($0.message)" } ?? "Empty workout")
                                                   : Plan(workout: w, blocks: p.blocks, problem: nil)
        }
        do { return Plan(workout: w, blocks: try blocks(from: w.steps), problem: nil) }
        catch { return Plan(workout: w, blocks: nil, problem: "\(error)") }
    }
    private func loadPresets() {
        let lube = (try? JSONDecoder().decode([Step].self, from: Data(presetLubeJSON.utf8))) ?? []
        vm.plans = [makePlan(PlannedWorkout(id: "preset-lube", name: "Lube proc", type: "Run", steps: lube))]
        vm.selected = 0; vm.loadMessage = "Preset workouts, not from Intervals."
    }
}

struct SettingsView: View {
    var done: () -> Void
    @StateObject private var model = SettingsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Intervals.icu").font(.headline)
            Text("Find both in Intervals.icu under Settings → Developer Settings. The key is stored in the Mac's Keychain.").font(.callout).foregroundColor(.secondary)
            TextField("Athlete ID (like i12345)", text: $model.athlete)
            SecureField(model.hasKey ? "API key saved — type a new one to replace it" : "API key", text: $model.key)
            Divider()
            Text("Run screen").font(.headline)
            Picker("Units", selection: $model.units) { ForEach(Units.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).frame(maxWidth: 260)
            Text("Speed, pace and distance on the run screen. The workout table always shows both.").font(.caption).foregroundColor(.secondary)
            Divider()
            Text("Countdown sound").font(.headline)
            HStack {
                Image(systemName: "speaker.fill")
                Slider(value: $model.volume, in: 0.05...1)
                Image(systemName: "speaker.wave.3.fill")
                Button("Preview") { Cue.preview() }
            }
            Text("Four ticks before each block change, then the change sound. This is relative to the Mac's volume.").font(.caption).foregroundColor(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: done)
                Button("Save") {
                    Credentials.athleteId = model.athlete
                    if !model.key.isEmpty { Credentials.apiKey = model.key }
                    done()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 440)
    }
}


final class SetupModel: ObservableObject {
    @Published var nickname: String
    @Published var minSpeed: String
    @Published var maxSpeed: String
    @Published var maxIncline: String
    init(_ p: Profile) {
        nickname = p.nickname
        minSpeed = SetupModel.text(p.minSpeed); maxSpeed = SetupModel.text(p.maxSpeed); maxIncline = SetupModel.text(p.maxIncline)
    }
    static func text(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
    func set(_ p: Profile) { minSpeed = Self.text(p.minSpeed); maxSpeed = Self.text(p.maxSpeed); maxIncline = Self.text(p.maxIncline) }
    private func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) }
    /// nil + message when a value does not make sense.
    func profile() -> (Profile?, String) {
        guard let lo = num(minSpeed), let hi = num(maxSpeed), let inc = num(maxIncline) else { return (nil, "Type numbers in the three fields.") }
        guard lo >= 0.5, hi > lo, hi <= 30 else { return (nil, "Speed: the maximum must be above the minimum (0.5 to 30 km/h).") }
        guard inc >= 0, inc <= 30 else { return (nil, "Incline must be between 0 and 30 %.") }
        return (Profile(nickname: nickname.trimmingCharacters(in: .whitespaces), minSpeed: lo, maxSpeed: hi, maxIncline: inc), "")
    }
}

/// Nickname and limits for one treadmill. The values read from the treadmill are offered as the suggestion.
struct TreadmillSetupView: View {
    @ObservedObject var link: TreadmillLink
    let id: UUID
    @StateObject private var model: SetupModel
    @StateObject private var error = ViewModel()
    init(link: TreadmillLink, id: UUID) {
        self.link = link; self.id = id
        _model = StateObject(wrappedValue: SetupModel(link.profiles[id.uuidString] ?? link.suggestion ?? Profile()))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(link.profiles[id.uuidString] == nil ? "New treadmill" : "Treadmill").font(.headline)
            Text("Bluetooth name: " + (link.devices.first { $0.id == id }?.advertised ?? "not in range")).font(.callout).foregroundColor(.secondary)
            TextField("Nickname (like “Gym treadmill”)", text: $model.nickname)
            Divider()
            Text("Limits the app may command").font(.headline)
            HStack { Text("Speed from").frame(width: 80, alignment: .leading); TextField("1", text: $model.minSpeed).frame(width: 60); Text("to"); TextField("8", text: $model.maxSpeed).frame(width: 60); Text("km/h") }
            HStack { Text("Incline up to").frame(width: 80, alignment: .leading); TextField("0", text: $model.maxIncline).frame(width: 60); Text("%  (0 = no incline)") }
            if let s = link.suggestion, link.connected, link.selectedID == id {
                HStack {
                    Text(String(format: "Read from the treadmill: %.1f–%.1f km/h, ", s.minSpeed, s.maxSpeed) + (s.maxIncline > 0 ? String(format: "incline up to %.0f%%", s.maxIncline) : "no incline"))
                        .font(.caption).foregroundColor(.secondary)
                    Button("Use these") { model.set(s) }.controlSize(.small)
                }
            } else {
                Text("Connect the treadmill to see the limits it reports.").font(.caption).foregroundColor(.secondary)
            }
            if !error.loadMessage.isEmpty { Text(error.loadMessage).font(.callout).foregroundColor(.red) }
            HStack {
                Spacer()
                Button("Later") { link.setupFor = nil }
                Button("Save") {
                    let (p, msg) = model.profile()
                    if let p { link.save(id, p) } else { error.loadMessage = msg }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 460)
    }
}


/// Three outlined chevrons, like a fast-forward sign (">>>"), pointing right or left.
struct Chevrons: Shape {
    var forward = true
    func path(in r: CGRect) -> Path {
        var p = Path()
        let step = r.width * 0.30, w = r.width * 0.34
        for i in 0..<3 {
            let x = r.minX + CGFloat(i) * step
            p.move(to: CGPoint(x: x, y: r.minY))
            p.addLine(to: CGPoint(x: x + w * 0.55, y: r.minY))
            p.addLine(to: CGPoint(x: x + w, y: r.midY))
            p.addLine(to: CGPoint(x: x + w * 0.55, y: r.maxY))
            p.addLine(to: CGPoint(x: x, y: r.maxY))
            p.addLine(to: CGPoint(x: x + w * 0.45, y: r.midY))
            p.closeSubpath()
        }
        return forward ? p : p.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: r.minX + r.maxX, ty: 0))
    }
}
