import SwiftUI
import UniformTypeIdentifiers

// MARK: - Supplements screen (12.2.0)
//
// Opened from the pills button in the Coach composer, alongside the fork-and-knife food log. The top
// section is TODAY: every preloaded supplement with its dose and a tap-to-tick circle; tapping a
// complete row undoes one dose. Below it: the last 7 days of history, the list editor (name, dose,
// times per day), and a CSV share of the whole log.

struct SupplementLogView: View {
    @ObservedObject private var store = SupplementStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var editing: Supplement?
    @State private var adding = false
    /// CSV import (12.2.1): the macOS picker presentation, the busy flag and the last result line.
    #if os(macOS)
    @State private var showingCsvImporter = false
    #endif
    @State private var csvImporting = false
    @State private var csvSummary: String?
    @State private var csvFailed = false

    var body: some View {
        NavigationStack {
            Form {
                todaySection
                if !store.supplements.isEmpty { historySection }
                manageSection
                importSection
                if !store.state.taken.isEmpty {
                    Section { ShareLink("Share supplement table (CSV)", item: SupplementStore.csv(store.state)) }
                }
            }
            .navigationTitle("Supplements")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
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

    @ViewBuilder private var todaySection: some View {
        Section {
            if store.supplements.isEmpty {
                Text("Add your supplements once, then tick each dose off as you take it.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.supplements) { s in
                    let taken = store.dosesTaken(s, day: today)
                    Button { store.toggle(s) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name)
                                Text(detail(s, taken: taken)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: store.isComplete(s, day: today) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 22))
                                .foregroundStyle(store.isComplete(s, day: today) ? Color.green : Color.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(s.name), \(taken) of \(s.timesPerDay) doses taken")
                }
            }
        } header: {
            HStack {
                Text("Today")
                Spacer()
                if !store.supplements.isEmpty {
                    Text(todayProgress).monospacedDigit().textCase(nil)
                }
            }
        }
    }

    private func detail(_ s: Supplement, taken: Int) -> String {
        var parts = [s.dose]
        parts.append(s.timesPerDay == 1 ? "1 dose a day" : "\(taken) of \(s.timesPerDay) taken")
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var todayProgress: String {
        let planned = store.supplements.reduce(0) { $0 + $1.timesPerDay }
        let taken = store.supplements.reduce(0) { $0 + min($1.timesPerDay, store.dosesTaken($1, day: today)) }
        return "\(taken) of \(planned) taken"
    }

    @ViewBuilder private var historySection: some View {
        Section {
            ForEach(store.recentDays().dropFirst(), id: \.self) { day in
                let planned = store.supplements.reduce(0) { $0 + $1.timesPerDay }
                let taken = store.supplements.reduce(0) { $0 + min($1.timesPerDay, store.dosesTaken($1, day: day)) }
                HStack {
                    Text(day)
                    Spacer()
                    // Backfill (12.2.1): every history row gets the control — a day nobody ticked is
                    // filled in after the fact, and a partial day can be topped up to the full plan.
                    if taken == 0 {
                        Button("Backfill") { backfill(day: day) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } else {
                        Text("\(taken) of \(planned)").monospacedDigit()
                            .foregroundStyle(taken >= planned ? Color.green : Color.primary)
                        if taken < planned {
                            Button("Top up") { backfill(day: day) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
        } header: {
            Text("Last 7 days")
        } footer: {
            Text("Forgot to tick a day? Backfill marks the whole plan taken. Top up completes a partly ticked day.")
                .font(.caption)
        }
    }

    /// Mark every supplement's full daily plan taken for `day`. Topping up a partial day keeps the
    /// doses already ticked (the max of what's recorded and the plan), so nothing is lost.
    private func backfill(day: String) {
        for s in store.supplements {
            let current = store.dosesTaken(s, day: day)
            store.setDosesTaken(max(current, s.timesPerDay), for: s, day: day)
        }
    }

    // MARK: - CSV import (12.2.1)

    @ViewBuilder private var importSection: some View {
        Section {
            Button {
                presentCsvImporter()
            } label: {
                Label(csvImporting ? "Importing…" : "Import from CSV…", systemImage: "square.and.arrow.down")
            }
            .disabled(csvImporting)
            if let s = csvSummary {
                Text(s)
                    .font(.caption)
                    .foregroundStyle(csvFailed ? Color.red : Color.secondary)
            }
        } header: {
            Text("Bring in a CSV")
        } footer: {
            Text("Accepts the shared supplement table (date, supplement, dose, planned, taken) or any file with those columns. Names that match fold onto your list; new names are added. Importing only adds doses — it never undoes ones you already ticked.")
                .font(.caption)
        }
    }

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

    @ViewBuilder private var manageSection: some View {
        Section {
            ForEach(store.supplements) { s in
                Button { editing = s } label: {
                    HStack {
                        Text(s.name)
                        Spacer()
                        Text(s.dose).font(.caption).foregroundStyle(.secondary)
                        if s.timesPerDay > 1 {
                            Text("×\(s.timesPerDay)/day").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onDelete { idx in
                for i in idx { store.remove(store.supplements[i].id) }
            }
            Button { adding = true } label: {
                Label("Add supplement", systemImage: "plus.circle.fill")
            }
        } header: {
            Text("Your supplements")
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
