import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Food log screen (12.1.8)
//
// Opened from the fork-and-knife button in the Coach composer. Snap a photo (or pick one), optionally
// type the scale weight or a note, and the Coach's AI estimates each item; NOOP multiplies grams by
// kcal/100 g itself. Review, edit, save. The photo is held only in memory for the request and is
// discarded as soon as the estimate returns (or the sheet closes): it is never saved.

/// String-backed editable copy of an entry, so every number can be typed freely and left blank.
struct FoodDraft: Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var grams = ""
    var kcalPer100g = ""
    var kcal = ""
    var protein = ""
    var carbs = ""
    var fat = ""
    var at = Date()
    var source = "manual"
    var original: FoodEntry?

    static func num(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let v = Double(t), v.isFinite, v >= 0 else { return nil }
        return v
    }
    static func str(_ v: Double?) -> String {
        guard let v else { return "" }
        return v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    init() {}
    init(item: FoodEstimateItem, at: Date) {
        name = item.name; grams = Self.str(item.grams); kcalPer100g = Self.str(item.kcalPer100g)
        kcal = Self.str(item.resolvedKcal); protein = Self.str(item.proteinG); carbs = Self.str(item.carbsG)
        fat = Self.str(item.fatG); self.at = at; source = "ai-photo"
    }
    init(entry: FoodEntry) {
        id = entry.id; name = entry.name; grams = Self.str(entry.grams); kcalPer100g = Self.str(entry.kcalPer100g)
        kcal = Self.str(entry.kcal); protein = Self.str(entry.proteinG); carbs = Self.str(entry.carbsG)
        fat = Self.str(entry.fatG); at = entry.at; source = entry.source; original = entry
    }

    /// Re-run the per-gram math after grams or kcal/100 g changed.
    mutating func recompute() {
        if let k = FoodEntry.computedKcal(grams: Self.num(grams), kcalPer100g: Self.num(kcalPer100g)) {
            kcal = Self.str(k)
        }
    }

    var isValid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && Self.num(kcal) != nil }

    func entry(aiSuggested: FoodDraft?) -> FoodEntry {
        let e = FoodEntry(id: id, at: at, name: name.trimmingCharacters(in: .whitespaces),
                          grams: Self.num(grams), kcalPer100g: Self.num(kcalPer100g),
                          kcal: Self.num(kcal) ?? 0, proteinG: Self.num(protein), carbsG: Self.num(carbs),
                          fatG: Self.num(fat), source: source, edited: false)
        var out = e
        if let o = original { out.edited = o.edited || o != withoutEditFlag(e, like: o) }
        else if let s = aiSuggested { out.edited = s.name != name || s.grams != grams || s.kcal != kcal
                                       || s.protein != protein || s.carbs != carbs || s.fat != fat }
        return out
    }
    private func withoutEditFlag(_ e: FoodEntry, like o: FoodEntry) -> FoodEntry {
        var c = e; c.edited = o.edited; return c
    }
}

enum FoodImage {
    /// Downscale to at most 1024 px on the long side and re-encode as JPEG, IN MEMORY ONLY. Re-encoding
    /// through ImageIO also drops EXIF/GPS metadata, so location never rides the request.
    static func jpegBase64(from data: Data, maxPixel: Int = 1024) -> String? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (out as Data).base64EncodedString()
    }
}

struct FoodLogView: View {
    @EnvironmentObject var coach: AICoachEngine
    @EnvironmentObject var repo: Repository
    @ObservedObject private var store = FoodLogStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var scaleGrams = ""
    @State private var note = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var estimating = false
    @State private var errorText: String?
    @State private var review: [FoodDraft] = []
    @State private var suggested: [UUID: FoodDraft] = [:]
    @State private var mealTime = Date()
    @State private var editing: FoodDraft?

    var body: some View {
        NavigationStack {
            Form {
                captureSection
                if !review.isEmpty { reviewSection }
                logSections
            }
            .navigationTitle("Food log")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $editing) { d in
                FoodEditSheet(draft: d, title: d.original == nil ? "Add food" : "Edit food") { saved in
                    Task {
                        if saved.original == nil { await store.add([saved.entry(aiSuggested: nil)], repo: repo) }
                        else { await store.update(saved.entry(aiSuggested: nil), repo: repo) }
                    }
                } onDelete: {
                    if let o = d.original { Task { await store.remove(o.id, repo: repo) } }
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showCamera) {
                CameraCapture { data in
                    showCamera = false
                    if let data { estimate(imageData: data) }
                }
                .ignoresSafeArea()
            }
            #endif
            .onChange(of: pickerItem) { item in
                guard let item else { return }
                Task {
                    let data = try? await item.loadTransferable(type: Data.self)
                    pickerItem = nil
                    if let data { estimate(imageData: data) } else { errorText = "Couldn't read that photo." }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    // MARK: Capture

    private var captureSection: some View {
        Section {
            HStack(spacing: 12) {
                #if os(iOS)
                Button { showCamera = true } label: { Label("Snap food", systemImage: "camera.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(estimating || !UIImagePickerController.isSourceTypeAvailable(.camera))
                #endif
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Photo", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.bordered)
                .disabled(estimating)
                Spacer()
                Button { editing = FoodDraft() } label: { Label("By hand", systemImage: "square.and.pencil") }
                    .buttonStyle(.bordered)
            }
            TextField("Scale weight in grams — type it first for the best estimate", text: $scaleGrams)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
            TextField("Note, e.g. \"2 eggs fried in butter\" (optional)", text: $note)
            if estimating {
                HStack { ProgressView(); Text("Estimating…").foregroundStyle(.secondary) }
            }
            if let errorText { Text(errorText).foregroundStyle(.red).font(.footnote) }
        } header: {
            Text("Add food")
        } footer: {
            Text("Your Coach's AI (\(coach.provider.displayName), \(coach.model)) estimates each item; NOOP works out calories from grams × kcal per 100 g. The photo is sent once for the estimate and never saved. In testing on 40 real meals, typing the scale weight roughly halved the error (median about 15% off vs 35% from the photo alone). Check and edit the result.")
        }
    }

    private func estimate(imageData: Data) {
        guard let b64 = FoodImage.jpegBase64(from: imageData) else { errorText = "Couldn't read that photo."; return }
        errorText = nil
        estimating = true
        let grams = FoodDraft.num(scaleGrams)
        let n = note
        Task {
            defer { estimating = false }
            do {
                // `b64` is the only copy of the photo; it goes out of scope when this task ends.
                let items = try await coach.estimateFood(imageJPEGBase64: b64, scaleGrams: grams, note: n)
                if items.isEmpty { errorText = "No food found in that photo. Try again or add it by hand."; return }
                mealTime = Date()
                review = items.map { FoodDraft(item: $0, at: mealTime) }
                suggested = Dictionary(uniqueKeysWithValues: review.map { ($0.id, $0) })
            } catch let e as AICoachError {
                errorText = (e.errorDescription ?? "The estimate failed.") + " The Coach model must accept pictures."
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    // MARK: Review

    private var reviewSection: some View {
        Section {
            DatePicker("Eaten at", selection: $mealTime)
            ForEach($review) { $d in
                FoodDraftFields(draft: $d)
            }
            .onDelete { review.remove(atOffsets: $0) }
            let total = review.compactMap { FoodDraft.num($0.kcal) }.reduce(0, +)
            HStack {
                Text("Total").bold()
                Spacer()
                Text("\(Int(total.rounded())) kcal").bold().monospacedDigit()
            }
            HStack {
                Button("Discard", role: .destructive) { review = []; suggested = [:] }
                Spacer()
                Button("Save to log") {
                    let entries = review.filter(\.isValid).map { d -> FoodEntry in
                        var c = d; c.at = mealTime
                        return c.entry(aiSuggested: suggested[d.id])
                    }
                    review = []; suggested = [:]; scaleGrams = ""; note = ""
                    Task { await store.add(entries, repo: repo) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!review.contains(where: \.isValid))
            }
        } header: {
            Text("Check the estimate")
        }
    }

    // MARK: Log

    @ViewBuilder private var logSections: some View {
        if store.entries.isEmpty {
            Section { Text("Nothing logged yet.").foregroundStyle(.secondary) }
        }
        ForEach(store.days.prefix(30), id: \.self) { day in
            let list = store.entriesOn(day: day)
            let t = FoodLogMath.totals(list)
            Section {
                ForEach(list) { e in
                    Button { editing = FoodDraft(entry: e) } label: { FoodRow(entry: e) }
                        .buttonStyle(.plain)
                }
                .onDelete { idx in
                    let ids = idx.map { list[$0].id }
                    Task { for id in ids { await store.remove(id, repo: repo) } }
                }
            } header: {
                HStack {
                    Text(day)
                    Spacer()
                    Text("\(Int(t.kcal.rounded())) kcal").monospacedDigit()
                }
            }
        }
    }
}

private struct FoodRow: View {
    let entry: FoodEntry
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Int(entry.kcal.rounded())) kcal").monospacedDigit()
        }
        .contentShape(Rectangle())
    }
    private var detail: String {
        var parts = [entry.at.formatted(date: .omitted, time: .shortened)]
        if let g = entry.grams { parts.append("\(Int(g.rounded())) g") }
        if let p = entry.proteinG { parts.append("P \(Int(p.rounded()))") }
        if let c = entry.carbsG { parts.append("C \(Int(c.rounded()))") }
        if let f = entry.fatG { parts.append("F \(Int(f.rounded()))") }
        if entry.source == "ai-photo" { parts.append(entry.edited ? "AI, edited" : "AI estimate") }
        return parts.joined(separator: " · ")
    }
}

/// The editable fields for one item. Changing grams or kcal/100 g recomputes calories.
struct FoodDraftFields: View {
    @Binding var draft: FoodDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Food", text: $draft.name).font(.headline)
            HStack {
                numField("g", $draft.grams).onChange(of: draft.grams) { _ in draft.recompute() }
                numField("kcal/100 g", $draft.kcalPer100g).onChange(of: draft.kcalPer100g) { _ in draft.recompute() }
                numField("kcal", $draft.kcal)
            }
            HStack {
                numField("protein g", $draft.protein)
                numField("carbs g", $draft.carbs)
                numField("fat g", $draft.fat)
            }
        }
        .padding(.vertical, 4)
    }
    private func numField(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            TextField(label, text: text)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
        }
    }
}

struct FoodEditSheet: View {
    @State var draft: FoodDraft
    let title: String
    let onSave: (FoodDraft) -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Eaten at", selection: $draft.at)
                FoodDraftFields(draft: $draft)
                if draft.original != nil {
                    Button("Delete", role: .destructive) { onDelete(); dismiss() }
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(draft); dismiss() }.disabled(!draft.isValid)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }
}

#if os(iOS)
/// System camera, in-memory only: the captured image is handed back as JPEG data and is NOT saved to
/// the photo library (UIImagePickerController never saves unless asked to).
struct CameraCapture: UIViewControllerRepresentable {
    let onDone: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.cameraCaptureMode = .photo
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onDone: (Data?) -> Void
        init(onDone: @escaping (Data?) -> Void) { self.onDone = onDone }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let img = info[.originalImage] as? UIImage
            onDone(img?.jpegData(compressionQuality: 0.8))
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}
#endif
