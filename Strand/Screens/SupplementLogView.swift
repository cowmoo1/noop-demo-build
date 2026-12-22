import SwiftUI
import UniformTypeIdentifiers

// MARK: - Supplements screen (12.2.0, redesigned 12.2.4)
//
// Opened from the pills button in the Coach composer, alongside the fork-and-knife food log.
// 12.2.4 layout, one short screen instead of four stacked lists:
//   1. A summary card for the selected day: progress ring, "n of m taken", the streak, and Take all.
//   2. A 7-day strip of small rings. Tapping a past day selects it, so a forgotten day is ticked the
//      same way as today (this replaces the old Backfill / Top up rows).
//   3. The list itself, grouped by time of day when timings are set. Tap a row to tick one dose (a
//      complete row undoes one); swipe or long-press to edit or delete. The separate "Your supplements"
//      editor list is gone — editing lives on the rows.
// Add, CSV import and CSV share sit in the toolbar.

struct SupplementLogView: View {
    @ObservedObject private var store = SupplementStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var editing: Supplement?
    @State private var adding = false
    @State private var selectedDay: String
    /// CSV import (12.2.1): the macOS picker presentation, the busy flag and the last result line.
    #if os(macOS)
    @State private var showingCsvImporter = false
    #endif
    @State private var csvImporting = false
    @State private var csvSummary: String?
    @State private var csvFailed = false

    /// - Parameter initialDay: the day to open on; today when nil.
    init(initialDay: String? = nil) {
        _selectedDay = State(initialValue: initialDay ?? Repository.dayString(Date()))
    }

    var body: some View {
        NavigationStack {
            Form {
                if store.supplements.isEmpty {
                    emptySection
                } else {
                    Section { summaryCard }
                    Section { weekStrip }
                    listSections
                }
                if let s = csvSummary {
                    Section {
                        Text(s).font(.caption).foregroundStyle(csvFailed ? Color.red : Color.secondary)
                    }
                }
            }
            .navigationTitle("Supplements")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { adding = true } label: { Label("Add supplement", systemImage: "plus") }
                        Button { presentCsvImporter() } label: {
                            Label(csvImporting ? "Importing…" : "Import from CSV…", systemImage: "square.and.arrow.down")
                        }
                        .disabled(csvImporting)
                        if !store.state.taken.isEmpty {
                            ShareLink(item: SupplementStore.csv(store.state)) {
                                Label("Share table (CSV)", systemImage: "square.and.arrow.up")
                            }
                        }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    .accessibilityLabel("Add, import or share")
                }
            }
            .sheet(item: $editing) { s in
                SupplementEditSheet(supplement: s, isNew: false) { saved in
                    store.upsert(saved)
                } onDelete: {
                    store.remove(s.id)
                }
            }
            .sheet(isPresented: $adding) {
                SupplementEditSheet(supplement: Supplement(name: ""), isNew: true) { saved in
                    store.upsert(saved)
                } onDelete: {}
            }
            #if os(macOS)
            .fileImporter(isPresented: $showingCsvImporter,
                          allowedContentTypes: [.commaSeparatedText, .plainText],
                          allowsMultipleSelection: false) { result in
                if case let .success(urls) = result, let url = urls.first { importCSV(url: url) }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }

    private var today: String { Repository.dayString(Date()) }

    // MARK: - Empty state

    private var emptySection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "pills.circle")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text("Add your supplements once, then tick each dose off as you take it.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button { adding = true } label: { Label("Add supplement", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                Button { presentCsvImporter() } label: { Text("or import a CSV") }
                    .buttonStyle(.borderless)
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Summary card

    private var summaryCard: some View {
        let t = store.dayTotals(selectedDay)
        let fraction = t.planned > 0 ? Double(t.taken) / Double(t.planned) : 0
        let done = t.planned > 0 && t.taken >= t.planned
        let streak = store.streak()
        return HStack(spacing: 16) {
            ProgressRing(fraction: fraction, color: done ? .green : .accentColor, lineWidth: 7)
                .frame(width: 58, height: 58)
                .overlay(
                    Image(systemName: done ? "checkmark" : "pills.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(done ? Color.green : Color.accentColor)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(selectedDay == today ? "Today" : Self.longLabel(selectedDay))
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(t.taken) of \(t.planned) taken")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                if streak > 0 {
                    Label("\(streak)-day streak", systemImage: "flame.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            if !done {
                Button("Take all") { store.completeDay(selectedDay) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityHint("Marks every dose taken for this day")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Week strip

    private var weekStrip: some View {
        HStack(spacing: 0) {
            ForEach(store.recentDays().reversed(), id: \.self) { day in
                let t = store.dayTotals(day)
                let fraction = t.planned > 0 ? Double(t.taken) / Double(t.planned) : 0
                let selected = day == selectedDay
                Button { selectedDay = day } label: {
                    VStack(spacing: 4) {
                        Text(Self.weekdayLetter(day))
                            .font(.caption2.weight(selected ? .bold : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                        ZStack {
                            ProgressRing(fraction: fraction, color: fraction >= 1 ? .green : .accentColor, lineWidth: 3)
                            Text(Self.dayNumber(day))
                                .font(.caption2.weight(.semibold)).monospacedDigit()
                        }
                        .frame(width: 32, height: 32)
                        .padding(3)
                        .background(selected ? Color.accentColor.opacity(0.15) : Color.clear, in: Circle())
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(Self.longLabel(day)), \(t.taken) of \(t.planned) taken")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - The list, grouped by time of day

    private static let timingOrder: [String?] = ["morning", "midday", "evening", "bedtime", nil]

    @ViewBuilder private var listSections: some View {
        let grouped = store.supplements.contains { $0.timing != nil }
        if grouped {
            ForEach(Self.timingOrder, id: \.self) { timing in
                let items = store.supplements.filter { $0.timing == timing }
                if !items.isEmpty {
                    Section {
                        ForEach(items) { row($0) }
                    } header: {
                        Label(SupplementTiming.label(timing), systemImage: SupplementTiming.icon(timing))
                    }
                }
            }
        } else {
            Section {
                ForEach(store.supplements) { row($0) }
            }
        }
        Section {
        } footer: {
            Text(selectedDay == today
                 ? "Tap to tick a dose; tap a finished one to undo. Swipe or press and hold to edit. Pick an earlier day above to fill in one you missed."
                 : "Ticking for \(Self.longLabel(selectedDay)). Tap Today in the strip to go back.")
                .font(.caption)
        }
    }

    private func row(_ s: Supplement) -> some View {
        let taken = store.dosesTaken(s, day: selectedDay)
        let plan = store.plan(for: s, day: selectedDay)
        let complete = taken >= plan
        return Button { store.toggle(s, day: selectedDay) } label: {
            HStack(spacing: 12) {
                Image(systemName: complete ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(complete ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.name)
                        .strikethrough(complete, color: .secondary)
                        .foregroundStyle(complete ? Color.secondary : Color.primary)
                    if !s.dose.isEmpty {
                        Text(s.dose).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if plan > 1 {
                    HStack(spacing: 4) {
                        ForEach(0..<plan, id: \.self) { i in
                            Circle()
                                .fill(i < taken ? Color.green : Color.secondary.opacity(0.25))
                                .frame(width: 8, height: 8)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { store.remove(s.id) } label: { Label("Delete", systemImage: "trash") }
            Button { editing = s } label: { Label("Edit", systemImage: "pencil") }
        }
        .contextMenu {
            Button { editing = s } label: { Label("Edit", systemImage: "pencil") }
            if taken > 0 {
                Button { store.undo(s, day: selectedDay) } label: { Label("Undo one dose", systemImage: "arrow.uturn.backward") }
            }
            Button(role: .destructive) { store.remove(s.id) } label: { Label("Delete", systemImage: "trash") }
        }
        .accessibilityLabel("\(s.name), \(taken) of \(plan) doses taken")
    }

    // MARK: - Day labels

    private static let dayParser: DateFormatter = {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current; f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func weekdayLetter(_ day: String) -> String {
        guard let d = dayParser.date(from: day) else { return "" }
        return String(d.formatted(.dateTime.weekday(.narrow)))
    }

    private static func dayNumber(_ day: String) -> String {
        guard let d = dayParser.date(from: day) else { return day }
        return d.formatted(.dateTime.day())
    }

    private static func longLabel(_ day: String) -> String {
        guard let d = dayParser.date(from: day) else { return day }
        return d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    // MARK: - CSV import (12.2.1)

    private func presentCsvImporter() {
        #if os(iOS)
        Task {
            guard let url = await DocumentPicker.importFile([.commaSeparatedText, .plainText]) else { return }
            importCSV(url: url)
        }
        #else
        showingCsvImporter = true
        #endif
    }

    private func importCSV(url: URL) {
        csvImporting = true
        csvSummary = nil
        csvFailed = false
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            // Spreadsheet exports are not always UTF-8; Latin-1 decodes any byte.
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let result = store.applyImport(text)
            guard result.daysImported > 0 else {
                csvSummary = "No usable rows found. Check the file has date and supplement columns."
                csvFailed = true
                csvImporting = false
                return
            }
            csvSummary = result.summary
            csvFailed = false
        } catch {
            csvSummary = "Import failed: \(error.localizedDescription)"
            csvFailed = true
        }
        csvImporting = false
    }
}

/// A plain progress ring (track + arc) used by the summary card and the week strip.
private struct ProgressRing: View {
    let fraction: Double
    let color: Color
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// 12.2.4: time-of-day labels and icons for the grouped list and the edit sheet.
enum SupplementTiming {
    static let all: [String] = ["morning", "midday", "evening", "bedtime"]
    static func label(_ t: String?) -> String {
        switch t {
        case "morning": return "Morning"
        case "midday":  return "Midday"
        case "evening": return "Evening"
        case "bedtime": return "Bedtime"
        default:        return "Any time"
        }
    }
    static func icon(_ t: String?) -> String {
        switch t {
        case "morning": return "sunrise"
        case "midday":  return "sun.max"
        case "evening": return "sunset"
        case "bedtime": return "moon.zzz"
        default:        return "clock"
        }
    }
}

/// The add/edit sheet: name, dose as printed on the bottle, and planned doses per day.
struct SupplementEditSheet: View {
    @State var supplement: Supplement
    let isNew: Bool
    let onSave: (Supplement) -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (e.g. Vitamin D)", text: $supplement.name)
                TextField("Dose (e.g. 2000 IU)", text: $supplement.dose)
                Picker("When", selection: $supplement.timing) {
                    Text("Any time").tag(String?.none)
                    ForEach(SupplementTiming.all, id: \.self) { t in
                        Label(SupplementTiming.label(t), systemImage: SupplementTiming.icon(t)).tag(String?.some(t))
                    }
                }
                Stepper(value: $supplement.timesPerDay, in: 1...6) {
                    HStack {
                        Text("Doses per day")
                        Spacer()
                        Text("\(supplement.timesPerDay)").monospacedDigit()
                    }
                }
                if !isNew {
                    Button("Delete", role: .destructive) { onDelete(); dismiss() }
                }
            }
            .navigationTitle(isNew ? "Add supplement" : "Edit supplement")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(supplement); dismiss() }
                        .disabled(supplement.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }
}
