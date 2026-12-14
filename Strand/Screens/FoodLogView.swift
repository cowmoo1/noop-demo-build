import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Food log screen (12.1.8)
//
// Opened from the fork-and-knife button in the Coach composer. Type what you ate (a photo is optional)
// and Save: the words are stored at once and the Coach's AI fills in the numbers afterwards. Tap an
// entry to change it. The photo is held only in memory for the request: it is never saved.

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
    var note: String?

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
        note = entry.note
        if entry.isPending { kcal = "" }
    }

    /// Re-run the per-gram math after grams or kcal/100 g changed.
    mutating func recompute() {
        if let k = FoodEntry.computedKcal(grams: Self.num(grams), kcalPer100g: Self.num(kcalPer100g)) {
            kcal = Self.str(k)
        }
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && (source == "note" || Self.num(kcal) != nil)
    }

    func entry(aiSuggested: FoodDraft?) -> FoodEntry {
        let e = FoodEntry(id: id, at: at, name: name.trimmingCharacters(in: .whitespaces),
                          grams: Self.num(grams), kcalPer100g: Self.num(kcalPer100g),
                          kcal: Self.num(kcal) ?? 0, proteinG: Self.num(protein), carbsG: Self.num(carbs),
                          fatG: Self.num(fat),
                          source: source == "note" && Self.num(kcal) != nil ? "manual" : source,
                          edited: false, note: note)
        var out = e
        if out.isPending { out.note = out.name }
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

    @State private var text = ""
    @State private var scaleGrams = ""
    @State private var photo: String?
    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var errorText: String?
    @State private var readingPhoto = false
    @State private var editing: FoodDraft?

    var body: some View {
        NavigationStack {
            Form {
                captureSection
                logSections
            }
            .navigationTitle("Food log")
            // Notes whose estimate failed earlier get another try each time the log opens (12.2.2).
            .task { store.retryPending(coach: coach, repo: repo) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $editing) { d in
                FoodEditSheet(draft: d, title: d.original == nil ? "Add food" : "Edit food") { saved in
                    Task {
                        await store.update(saved.entry(aiSuggested: nil), repo: repo)
                    }
                } onDelete: {
                    if let o = d.original { Task { await store.remove(o.id, repo: repo) } }
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showCamera) {
                CameraCapture { data in
                    showCamera = false
                    if let data { attach(data) }
                }
                .ignoresSafeArea()
            }
            #endif
            .onChange(of: pickerItem) { item in
                guard let item else { return }
                Task {
                    let data = try? await item.loadTransferable(type: Data.self)
                    pickerItem = nil
                    if let data { attach(data) } else { errorText = "Couldn't read that photo." }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    // MARK: Capture

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var captureSection: some View {
        Section {
            HStack(spacing: 12) {
                #if os(iOS)
                Button { showCamera = true } label: { Label("Snap food", systemImage: "camera.fill") }
                    .buttonStyle(.bordered)
                    .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                #endif
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Photo", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.bordered)
            }
            if photo != nil {
                HStack {
                    Label("Photo attached", systemImage: "checkmark.circle.fill")
                    Spacer()
                    Button("Remove") { photo = nil }.buttonStyle(.borderless)
                }
            }
            TextField("What did you eat?", text: $text)
            TextField("Scale weight in grams (optional)", text: $scaleGrams)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
            Button("Save") { saveMeal() }
                .buttonStyle(.borderedProminent)
                .disabled(words.isEmpty && photo == nil)
            if readingPhoto || !store.estimating.isEmpty {
                HStack { ProgressView(); Text("Estimating…").foregroundStyle(.secondary) }
            }
            if let message = errorText ?? store.lastProblem {
                Text(message).foregroundStyle(.red).font(.footnote)
            }
        } header: {
            Text("Add food")
        } footer: {
            Text("Words, a photo, or both. Your words are saved straight away and \(coach.model) estimates the calories after. The photo is used once and never saved.")
        }
    }

    private func attach(_ data: Data) {
        guard let b64 = FoodImage.jpegBase64(from: data) else { errorText = "Couldn't read that photo."; return }
        errorText = nil
        photo = b64
    }

    private func saveMeal() {
        errorText = nil
        let grams = FoodDraft.num(scaleGrams)
        if !words.isEmpty {
            store.save(note: words, photoBase64: photo, scaleGrams: grams, coach: coach, repo: repo)
            text = ""; scaleGrams = ""; photo = nil
            return
        }
        // Photo only: there are no words to fall back on, so keep the photo until something is saved.
        guard let b64 = photo else { return }
        photo = nil
        readingPhoto = true
        Task {
            defer { readingPhoto = false }
            var items: [FoodEstimateItem] = []
            var problem = ""
            do { items = try await coach.estimateFood(imageJPEGBase64: b64, scaleGrams: grams, note: "") }
            catch { problem = " (" + ((error as? AICoachError)?.errorDescription ?? error.localizedDescription) + ")" }
            if items.isEmpty {
                photo = b64
                errorText = "Couldn't tell what's in the photo\(problem). Type what it is and tap Save."
                return
            }
            let now = Date()
            scaleGrams = ""
            await store.add(items.map { FoodDraft(item: $0, at: now).entry(aiSuggested: nil) }, repo: repo)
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
                    // One row per entry, or swipe-to-delete would hit the wrong one.
                    VStack(alignment: .leading, spacing: 6) {
                        Button { editing = FoodDraft(entry: e) } label: { FoodRow(entry: e) }
                            .buttonStyle(.plain)
                        if e.isPending && !store.estimating.contains(e.id) {
                            Button("Estimate now") { store.estimate(e, photoBase64: nil, coach: coach, repo: repo) }
                                .buttonStyle(.borderless)
                                .font(.footnote)
                        }
                    }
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
        if !store.entries.isEmpty {
            Section {
                ShareLink("Share food table (CSV)", item: FoodLogStore.csv(store.entries))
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
            Text(entry.isPending ? "not estimated" : "\(Int(entry.kcal.rounded())) kcal").monospacedDigit()
        }
        .contentShape(Rectangle())
    }
    private var detail: String {
        var parts = [entry.at.formatted(date: .omitted, time: .shortened)]
        if let g = entry.grams { parts.append("\(Int(g.rounded())) g") }
        if let p = entry.proteinG { parts.append("P \(Int(p.rounded()))") }
        if let c = entry.carbsG { parts.append("C \(Int(c.rounded()))") }
        if let f = entry.fatG { parts.append("F \(Int(f.rounded()))") }
        if entry.source.hasPrefix("ai-") { parts.append(entry.edited ? "AI, edited" : "AI estimate") }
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
