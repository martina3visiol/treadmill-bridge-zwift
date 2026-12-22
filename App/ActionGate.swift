// The undo for the run buttons. Nothing reaches the belt until the 3 seconds of the overlay are over.
// Skips have a first phase: the interval number blinks orange and each click moves it; one second without a click opens the overlay.
import SwiftUI

enum GateAction: Equatable {
    case stop, pause, resume
    case skip(Int)          // the interval to land on (0-based)
}

final class ActionGate: ObservableObject {
    static let seconds = 3.0
    @Published private(set) var action: GateAction?       // the overlay is open while this is set
    @Published private(set) var remaining = 0.0
    @Published private(set) var skipTarget: Int?          // first phase of a skip: the blinking number

    var perform: ((GateAction) -> Void)?
    var currentInterval: () -> Int = { 0 }
    var lastInterval: () -> Int = { 0 }

    private var idleTimer: Timer?, tickTimer: Timer?
    private var openedAt = Date()
    var isOpen: Bool { action != nil }

    func request(_ a: GateAction) { guard action == nil else { return }; cancelSkip(); open(a) }

    func skip(by k: Int) {
        guard action == nil else { return }
        let base = skipTarget ?? currentInterval()
        let target = min(lastInterval(), max(0, base + k))
        if target == base { return }
        skipTarget = target
        idleTimer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: false) { [weak self] _ in self?.commitSkip() }
        RunLoop.main.add(t, forMode: .common); idleTimer = t
    }

    private func commitSkip() {
        guard let target = skipTarget else { return }
        skipTarget = nil
        if target != currentInterval() { open(.skip(target)) }
    }

    private func open(_ a: GateAction) {
        action = a; openedAt = Date(); remaining = Self.seconds
        tickTimer?.invalidate()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common); tickTimer = t
    }
    private func tick() {
        guard action != nil else { return }
        remaining = max(0, Self.seconds - Date().timeIntervalSince(openedAt))
        if remaining <= 0 { now() }
    }
    /// Does it at once (Return).
    func now() { guard let a = action else { return }; close(); perform?(a) }
    /// Undo: nothing was sent.
    func cancel() { close(); cancelSkip() }
    private func close() { tickTimer?.invalidate(); tickTimer = nil; action = nil }
    private func cancelSkip() { idleTimer?.invalidate(); idleTimer = nil; skipTarget = nil }
}

struct ActionOverlay: View {
    @ObservedObject var gate: ActionGate
    let title: String
    let color: Color

    var body: some View {
        ZStack {
            Color.black.opacity(0.88)
            VStack(spacing: 16) {
                Text(title.uppercased()).font(.system(size: 34, weight: .heavy, design: .rounded)).foregroundColor(color).lineLimit(1).minimumScaleFactor(0.4)
                SegmentDisplay(text: "\(max(1, Int(gate.remaining.rounded(.up))))", color: .white).frame(maxWidth: 560, maxHeight: .infinity)
                Button { gate.cancel() } label: {
                    Text("UNDO").font(.system(size: 44, weight: .heavy)).foregroundColor(.black)
                        .padding(.horizontal, 64).padding(.vertical, 14).background(RoundedRectangle(cornerRadius: 16).fill(Color.white))
                }.buttonStyle(.plain)
                Text("Click anywhere or press Esc to undo · Return to do it now").font(.title3).foregroundColor(.secondary)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15))
                        Capsule().fill(color).frame(width: g.size.width * CGFloat(gate.remaining / ActionGate.seconds))
                    }
                }.frame(width: 520, height: 12)
            }.padding(30)
            // keyboard: Esc undoes, Return does it now
            Button("") { gate.cancel() }.keyboardShortcut(.escape, modifiers: []).opacity(0).frame(width: 0, height: 0)
            Button("") { gate.now() }.keyboardShortcut(.return, modifiers: []).opacity(0).frame(width: 0, height: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { gate.cancel() }
    }
}
