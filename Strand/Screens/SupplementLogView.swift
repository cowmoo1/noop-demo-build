import SwiftUI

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

    var body: some View {
        NavigationStack {
            Form {
                todaySection
                if !store.supplements.isEmpty { historySection }
                manageSection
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
                    Text(taken == 0 ? "not taken" : "\(taken) of \(planned)").monospacedDigit()
                        .foregroundStyle(taken == 0 ? Color.secondary : (taken >= planned ? Color.green : Color.primary))
                }
            }
        } header: {
            Text("Last 7 days")
        }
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
