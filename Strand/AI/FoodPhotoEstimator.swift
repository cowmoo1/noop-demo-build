import Foundation

// MARK: - Food photo estimate (12.1.8)
//
// Sends ONE downscaled JPEG to the Coach's configured provider with a strict JSON-only instruction and
// returns the items it sees. The image travels only in this request's body; nothing is written to disk.
// Every provider the Coach supports can take an image here: OpenAI and Custom (OpenAI-compatible,
// e.g. OpenRouter or a local vision model) via an `image_url` data URI, Anthropic via a base64 `image`
// block, Gemini via `inline_data`. The model must be vision-capable; a text-only model's error is
// surfaced as-is.

/// One item the model identified. Numbers are optional because a model may omit any of them.
struct FoodEstimateItem: Equatable {
    var name: String
    var grams: Double?
    var kcalPer100g: Double?
    var kcal: Double?
    var proteinG: Double?
    var carbsG: Double?
    var fatG: Double?

    /// The calories NOOP will store: g × kcal/100 g when both are known (NOOP does the math), else
    /// the model's own total, else 0.
    var resolvedKcal: Double {
        FoodEntry.computedKcal(grams: grams, kcalPer100g: kcalPer100g) ?? max(0, kcal ?? 0).rounded()
    }
}

enum FoodPhotoEstimator {

    static let instruction = """
    You estimate food energy from a photo for a personal food log. Identify each distinct food or \
    drink item. If a kitchen scale is visible, read its display and use that weight in grams for the \
    item on it (convert oz or lb to grams; if the scale shows a tare or bowl, estimate the food only). \
    Otherwise estimate the portion weight in grams from the plate, utensils and packaging. For each item \
    give a typical energy density in kcal per 100 g for that food as prepared, and protein, carbs and \
    fat in grams for the portion. Reply with JSON ONLY, no prose, no code fences, in exactly this shape:
    {"items":[{"name":"","grams":0,"kcal_per_100g":0,"kcal":0,"protein_g":0,"carbs_g":0,"fat_g":0}]}
    If there is no food in the photo reply {"items":[]}.
    """

    /// The user prompt: the user's note and/or a weight they typed override what the model would guess.
    static func userPrompt(note: String, scaleGrams: Double?, hasPhoto: Bool = true) -> String {
        var s = hasPhoto ? "Estimate the food in this photo."
            : "There is no photo. Estimate the food from the user's words alone, assuming typical portions "
              + "for anything without an amount. Never reply with no items if any food or drink is named."
        if let g = scaleGrams, g > 0 {
            s += " The user weighed it: \(Int(g.rounded())) g total. Use this weight (split across items if there are several)."
        }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { s += " The user says: \"\(n)\"." }
        return s
    }

    /// Build the provider-specific request.
    static func request(provider: AIProvider, key: String, model: String,
                        imageJPEGBase64: String?, prompt: String) throws -> URLRequest {
        let dataURI = imageJPEGBase64.map { "data:image/jpeg;base64,\($0)" }
        var req: URLRequest
        var body: [String: Any]
        switch provider {
        case .openAI, .custom:
            if provider == .custom { try AIProvider.guardCustomBaseURL() }
            req = URLRequest(url: provider.endpoint)
            var parts: [[String: Any]] = [["type": "text", "text": prompt]]
            if let dataURI { parts.append(["type": "image_url", "image_url": ["url": dataURI]]) }
            body = [
                "model": model,
                "messages": [
                    ["role": "system", "content": instruction],
                    ["role": "user", "content": parts]
                ],
                "max_tokens": 3000
            ]
            if provider == .openAI {
                // Current OpenAI models want max_completion_tokens and default temperature.
                body.removeValue(forKey: "max_tokens")
                body["max_completion_tokens"] = 4096
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            } else {
                body["temperature"] = 0.2
                AIProvider.applyCustomAuthHeader(key, to: &req)
            }
        case .anthropic:
            req = URLRequest(url: provider.endpoint)
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            var parts: [[String: Any]] = [["type": "text", "text": prompt]]
            if let b64 = imageJPEGBase64 {
                parts.insert(["type": "image",
                              "source": ["type": "base64", "media_type": "image/jpeg", "data": b64]], at: 0)
            }
            body = [
                "model": model,
                "max_tokens": 3000,
                "system": instruction,
                "messages": [["role": "user", "content": parts]]
            ]
        case .gemini:
            guard let url = URL(string: "\(AIProvider.gemini.endpoint.absoluteString)/\(model):generateContent") else {
                throw AICoachError.network("invalid model id")
            }
            req = URLRequest(url: url)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            var parts: [[String: Any]] = [["text": prompt]]
            if let b64 = imageJPEGBase64 { parts.append(["inline_data": ["mime_type": "image/jpeg", "data": b64]]) }
            body = [
                "system_instruction": ["parts": [["text": instruction]]],
                "contents": [["role": "user", "parts": parts]],
                "generationConfig": ["temperature": 0.2, "maxOutputTokens": 4096,
                                     "responseMimeType": "application/json"]
            ]
        }
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 90
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    /// Pull the reply text out of any provider's response body.
    static func replyText(_ json: [String: Any]) -> String? {
        if let choices = json["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any] {
            if let s = msg["content"] as? String { return s }
            if let parts = msg["content"] as? [[String: Any]] {
                return parts.compactMap { $0["text"] as? String }.joined()
            }
        }
        if let content = json["content"] as? [[String: Any]] {
            return content.compactMap { $0["text"] as? String }.joined()
        }
        if let cands = json["candidates"] as? [[String: Any]],
           let content = cands.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        return nil
    }

    /// Parse the model's JSON reply. Tolerates code fences and prose around the object, string numbers
    /// and a bare array. Pure — unit-testable.
    static func parse(_ text: String) -> [FoodEstimateItem]? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = t.firstIndex(where: { $0 == "{" || $0 == "[" }),
           let b = t.lastIndex(where: { $0 == "}" || $0 == "]" }), a <= b {
            t = String(t[a...b])
        }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(t.utf8)) else { return nil }
        let rows: [[String: Any]]
        if let d = obj as? [String: Any] {
            rows = (d["items"] as? [[String: Any]]) ?? (d["foods"] as? [[String: Any]]) ?? []
        } else if let a = obj as? [[String: Any]] {
            rows = a
        } else { return nil }

        func num(_ v: Any?) -> Double? {
            if let d = v as? Double, d.isFinite { return d }
            if let i = v as? Int { return Double(i) }
            if let s = v as? String {
                let cleaned = s.filter { "0123456789.".contains($0) }
                return Double(cleaned)
            }
            return nil
        }
        return rows.compactMap { r in
            let name = ((r["name"] as? String) ?? (r["food"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            func pos(_ v: Double?) -> Double? { v.flatMap { $0 >= 0 ? $0 : nil } }
            return FoodEstimateItem(
                name: name,
                grams: pos(num(r["grams"]) ?? num(r["weight_g"])).flatMap { $0 > 0 ? $0 : nil },
                kcalPer100g: pos(num(r["kcal_per_100g"])),
                kcal: pos(num(r["kcal"]) ?? num(r["calories"])),
                proteinG: pos(num(r["protein_g"])),
                carbsG: pos(num(r["carbs_g"])),
                fatG: pos(num(r["fat_g"])))
        }
    }
}

extension AICoachEngine {
    /// Estimate the food from a photo and/or the user's words with the Coach's current provider, key and model.
    func estimateFood(imageJPEGBase64: String?, scaleGrams: Double?, note: String) async throws -> [FoodEstimateItem] {
        guard CoachBriefScheduler.coachMasterEnabled else { throw AICoachError.network("The Coach is switched off in Settings.") }
        guard let key = resolvedKey else { throw AICoachError.noKey }
        let req = try FoodPhotoEstimator.request(
            provider: provider, key: key, model: model, imageJPEGBase64: imageJPEGBase64,
            prompt: FoodPhotoEstimator.userPrompt(note: note, scaleGrams: scaleGrams,
                                                  hasPhoto: imageJPEGBase64 != nil))
        let json = try await performRequest(req, session: session)
        guard let text = FoodPhotoEstimator.replyText(json), let items = FoodPhotoEstimator.parse(text) else {
            throw emptyReplyError(json)
        }
        return items
    }
}
