// The workout editor: the Intervals text on the left, what it means (totals, profile, intervals) on the right, always in step.
import SwiftUI

let newWorkoutTemplate = """
Warmup
- 10m 6:00 Pace

Main
5x
- 3m 5:00 Pace
- 2m 6:30 Pace

Cool Down
- 5m 6:30 Pace
"""

final class EditorModel: ObservableObject {
    private(set) var isNew: Bool
    @Published private(set) var original: String       // the text as it is on Intervals (empty for a new workout)
    @Published var name: String
    @Published var text: String { didSet { parsed = parseWorkoutText(text) } }
    @Published private(set) var parsed: ParsedText
    @Published var picked: Int?
    @Published var confirmDelete = false
    @Published var hover: Int?
    @Published var expanded: Set<Int> = []
    @Published var showSave = false
    @Published var saveNote: String?                    // what was written the last time, for the line under the buttons
    @Published private(set) var previousText: String?   // the text before the last replacement
    var eventId: String?                                 // the workout in the calendar it was opened from, if any
    @Published var localFile: String?                    // the file on this Mac it was opened from, if any

    init(name: String, text: String, isNew: Bool, eventId: String? = nil, localFile: String? = nil) {
        self.name = name; self.text = text; self.isNew = isNew; self.eventId = eventId; self.localFile = localFile
        original = isNew ? "" : text
        parsed = parseWorkoutText(text)
    }
    var edited: Bool { isNew ? true : text != original }
    func revert() { text = original }
    func restorePrevious() { if let p = previousText { text = p } }
    /// After a successful write: this text is now the one on Intervals.
    func saved(text written: String, replacing old: String?, note: String) {
        if let old { previousText = old }
        original = written; isNew = false; saveNote = note
    }
}

struct WorkoutEditorView: View {
    @ObservedObject var model: EditorModel
    let taken: [String]                       // the names of the workouts shown, to number a new version
    let onRun: () -> Void
    let onClose: () -> Void
    let onSaved: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button { onClose() } label: { Label("Workouts", systemImage: "chevron.left") }
                if model.isNew {
                    TextField("Name", text: $model.name).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                } else { Text(model.name).font(.title3.bold()) }
                Text(model.isNew ? "new, not saved" : model.edited ? "edited" : "from Intervals")
                    .font(.caption.weight(.semibold)).padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(model.edited ? Color.yellow.opacity(0.25) : Color.gray.opacity(0.25)))
                Spacer()
            }
            HStack(alignment: .top, spacing: 16) {
                editorColumn.frame(minWidth: 340, idealWidth: 420, maxWidth: 520)
                if model.parsed.blocks.isEmpty {
                    Text("Nothing to show yet: write at least one step, for example “- 5m 6:00 Pace”.").foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    WorkoutDetail(name: "Preview", blocks: model.parsed.blocks, picked: model.picked, hover: model.hover,
                                  onPick: { model.picked = (model.picked == $0) ? nil : $0 }, onHover: { model.hover = $0 },
                                  expanded: model.expanded, onToggle: { if !model.expanded.insert($0).inserted { model.expanded.remove($0) } })
                        .frame(maxWidth: .infinity)
                }
            }
            HStack(spacing: 12) {
                Button { onRun() } label: { Text("Run this version").font(.system(size: 17, weight: .bold)).padding(.horizontal, 14).padding(.vertical, 4) }
                    .buttonStyle(.borderedProminent).tint(.green).disabled(model.parsed.hasErrors || model.parsed.blocks.isEmpty)
                Button { model.showSave = true } label: { Text("Save…").font(.system(size: 15, weight: .semibold)).padding(.horizontal, 6) }
                    .disabled(model.parsed.hasErrors || model.parsed.blocks.isEmpty || (!model.isNew && !model.edited && model.saveNote == nil))
                if !model.isNew { Button("Back to the Intervals version") { model.revert() }.disabled(!model.edited) }
                if model.previousText != nil { Button("Back to the previous text") { model.restorePrevious() } }
                if let f = model.localFile { Button("Delete from this Mac", role: .destructive) { model.confirmDelete = true }
                        .confirmationDialog("Delete \"\(model.name)\" from this Mac?", isPresented: $model.confirmDelete) {
                            Button("Delete", role: .destructive) { try? LocalWorkouts.delete(file: f); onSaved(); onClose() }
                        } }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let n = model.saveNote { Text(n).foregroundColor(.green) }
                    Text("The text is checked for syntax only: the treadmill's limits matter when you press Start.").foregroundColor(.secondary)
                }.font(.caption)
            }
            .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.3)))
        }
        .sheet(isPresented: $model.showSave) { SaveToIntervalsSheet(model: model, taken: taken, onSaved: onSaved) }
    }

    private var editorColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("WORKOUT TEXT (INTERVALS SYNTAX)").font(.system(size: 10, weight: .semibold)).tracking(1).foregroundColor(.secondary)
                Spacer()
                Button("All speeds as pace") { model.text = toPaceText(model.text) }.controlSize(.small)
                Button("All paces as km/h") { model.text = toKphText(model.text) }.controlSize(.small)
            }
            TextEditor(text: $model.text)
                .font(.system(size: 14, design: .monospaced)).scrollContentBackground(.hidden).disableAutocorrection(true)
                .padding(8).background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
                .frame(minHeight: 260, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 3) {
                if model.parsed.issues.isEmpty {
                    Text(model.parsed.blocks.isEmpty ? "" : "Understood: \(model.parsed.blocks.count) intervals, nothing to fix.").foregroundColor(.green)
                } else {
                    ForEach(Array(model.parsed.issues.enumerated()), id: \.offset) { _, x in
                        Text("Line \(x.line + 1): \(x.message)").foregroundColor(x.isError ? Color(red: 1, green: 0.42, blue: 0.4) : .orange)
                    }
                }
            }.font(.callout).frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        }
    }
}


// MARK: the confirmation before anything is written

final class SaveState: ObservableObject {
    enum Mode: Hashable { case local, newCalendar, newLibrary, replace }
    @Published var mode: Mode = .local
    @Published var name: String
    @Published var date = Date()
    @Published var folders: [LibraryFolder] = []
    @Published var folderId: Int?
    @Published var busy = false
    @Published var error: String?
    init(name: String) { self.name = name }
}

struct SaveToIntervalsSheet: View {
    @ObservedObject var model: EditorModel
    @StateObject private var st: SaveState
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(model: EditorModel, taken: [String], onSaved: @escaping () -> Void) {
        self.model = model; self.onSaved = onSaved
        _st = StateObject(wrappedValue: SaveState(name: model.isNew || model.localFile != nil ? model.name : nextVersionName(model.name, taken: taken)))
    }

    private var text: String { st.mode == .local ? model.text : toPaceText(model.text) }
    private var converts: Bool { toPaceText(model.text) != model.text }
    private var canReplace: Bool { model.eventId != nil && !model.isNew }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save").font(.title3.bold())
            Picker("", selection: $st.mode) {
                Text("On this Mac").tag(SaveState.Mode.local)
                Text("New, in the calendar").tag(SaveState.Mode.newCalendar)
                Text("New, in the library").tag(SaveState.Mode.newLibrary)
                if canReplace { Text("Replace the original").tag(SaveState.Mode.replace) }
            }.pickerStyle(.segmented).labelsHidden()

            switch st.mode {
            case .local:
                TextField("Name", text: $st.name).textFieldStyle(.roundedBorder)
                Text(LocalWorkouts.exists(name: st.name) ? "A workout with this name is already on this Mac: it will be replaced." : "Kept in a text file on this Mac, in the Intervals syntax. Nothing is sent to Intervals.")
                    .font(.callout).foregroundColor(LocalWorkouts.exists(name: st.name) ? .orange : .secondary)
            case .newCalendar:
                TextField("Name", text: $st.name).textFieldStyle(.roundedBorder)
                DatePicker("Day", selection: $st.date, displayedComponents: .date).frame(maxWidth: 260, alignment: .leading)
                Text("A new workout in your calendar. Nothing that is there is touched.").font(.callout).foregroundColor(.secondary)
            case .newLibrary:
                TextField("Name", text: $st.name).textFieldStyle(.roundedBorder)
                Picker("Folder", selection: $st.folderId) {
                    ForEach(st.folders) { Text($0.name).tag(Optional($0.id)) }
                }.frame(maxWidth: 360, alignment: .leading)
                Text("A new workout in your library. Nothing that is there is touched.").font(.callout).foregroundColor(.secondary)
            case .replace:
                Text("This replaces the text of “\(model.name)” in your calendar. Nothing else of it changes. The text it has now is copied to this Mac first, and you can put it back from the editor.")
                    .font(.callout).foregroundColor(.secondary)
            }
            if converts && st.mode != .local { Text("Speeds written in km/h are sent as pace, rounded to the second (for example 12.6kph becomes 4:46 Pace).").font(.callout).foregroundColor(.yellow) }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(diffRows) { row in
                        Text((row.kind == .added ? "+ " : row.kind == .removed ? "− " : "  ") + row.text)
                            .font(.system(size: 12, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundColor(row.kind == .added ? Color(red: 0.55, green: 0.94, blue: 0.64) : row.kind == .removed ? Color(red: 1, green: 0.62, blue: 0.6) : .secondary)
                            .background(row.kind == .added ? Color.green.opacity(0.15) : row.kind == .removed ? Color.red.opacity(0.15) : Color.clear)
                    }
                }.padding(8)
            }.frame(minHeight: 140, maxHeight: 280).background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.4)))

            if let e = st.error { Text(e).foregroundColor(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(st.busy)
                Button(st.busy ? "Saving…" : st.mode == .local ? "Save on this Mac" : st.mode == .replace ? "Write to Intervals" : "Create on Intervals") { write() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(st.busy || (st.mode != .replace && st.name.trimmingCharacters(in: .whitespaces).isEmpty) || (st.mode == .newLibrary && st.folderId == nil))
            }
        }
        .padding(20).frame(width: 620)
        .task { await loadFolders() }
    }

    /// For a replacement the changed lines; for a new workout the whole text, as it will be written.
    private var diffRows: [DiffLine] { st.mode == .replace ? lineDiff(model.original, text) : lineDiff("", text) }

    private func loadFolders() async {
        guard st.folders.isEmpty, let f = try? await Intervals.folders() else { return }
        st.folders = f
        st.folderId = f.first { $0.name.localizedCaseInsensitiveContains("running") }?.id ?? f.first?.id
    }

    private func write() {
        let body = text, name = st.name.trimmingCharacters(in: .whitespaces), mode = st.mode
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"; fmt.locale = Locale(identifier: "en_US_POSIX")
        let day = fmt.string(from: st.date), folder = st.folderId, folderName = st.folders.first { $0.id == st.folderId }?.name ?? ""
        st.busy = true; st.error = nil
        Task { @MainActor in
            do {
                var note = ""
                switch mode {
                case .local:
                    let url = try LocalWorkouts.save(name: name, text: body)
                    model.name = name; model.localFile = url.lastPathComponent
                    note = "Saved “\(name)” on this Mac."
                    model.saved(text: body, replacing: nil, note: note)
                case .replace:
                    guard let id = model.eventId else { throw IntervalsError.other("This workout has no calendar entry to replace.") }
                    let kept = backUpWorkoutText(name: model.name, text: model.original)
                    try await Intervals.updateWorkoutText(eventId: id, text: body)
                    note = "Written to Intervals." + (kept.map { " The previous text is in \($0.deletingLastPathComponent().path)." } ?? "")
                    model.saved(text: body, replacing: model.original, note: note)
                case .newCalendar:
                    let id = try await Intervals.addToCalendar(name: name, text: body, day: day)
                    model.name = name; model.eventId = id.isEmpty ? nil : id
                    note = "Created “\(name)” in your calendar on \(day)."
                    model.saved(text: body, replacing: nil, note: note)
                case .newLibrary:
                    _ = try await Intervals.addToLibrary(name: name, text: body, folder: folder ?? 0)
                    model.name = name
                    note = "Created “\(name)” in the library folder \(folderName)."
                    model.saved(text: body, replacing: nil, note: note)
                }
                link(note)
                onSaved(); dismiss()
            } catch {
                st.error = (error as? IntervalsError)?.description ?? error.localizedDescription
                st.busy = false
            }
        }
    }
    private func link(_ s: String) { sharedLink.note(s) }
}
