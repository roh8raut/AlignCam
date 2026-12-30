import Foundation

enum GeminiError: LocalizedError {
    case noKey, badModel, http(Int), badResponse

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your Gemini API key in Settings."
        case .badModel: return "The model ID in Settings is not valid."
        case .http(400), .http(401), .http(403): return "Gemini rejected the request. Check the API key and model ID."
        case .http(404): return "Model not found. Check the model ID in Settings."
        case .http(429): return "Gemini rate limit reached. Wait a moment and scan again."
        case .http(let code): return "Gemini error \(code). Try again."
        case .badResponse: return "Gemini returned an unreadable answer. Scan again."
        }
    }
}

enum GeminiClient {
    static let defaultModel = "gemini-helium"

    private static let prompt = """
    You are a professional photographer directing a beginner. The image is the live camera view.
    Pick the main subject and the single best shot the user can get by moving or tilting the phone a little and zooming.
    Return:
    - shot: name of the shot, max 4 words (e.g. "Close-up portrait", "Wide skyline").
    - instruction: one short command for anything beyond framing (angle, height, pose), max 10 words.
    - subject: bounding box of the main subject.
    - frame: the ideal framing. It MUST have the same aspect ratio as this image. A smaller box means zoom in.
      It may extend up to 20% outside the image if a wider view is better.
    - guide: composition guide used: thirds, golden, diagonal, center or symmetry.
    Boxes are [ymin, xmin, ymax, xmax] normalized to 0-1000.
    """

    /// Models this key can use for generateContent, e.g. "gemini-helium", "gemini-4-neon".
    static func listModels(key: String) async throws -> [String] {
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200")!,
                             timeoutInterval: 20)
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw GeminiError.http(code) }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = root["models"] as? [[String: Any]]
        else { throw GeminiError.badResponse }
        return models.compactMap { m -> String? in
            guard let name = m["name"] as? String,
                  let methods = m["supportedGenerationMethods"] as? [String],
                  methods.contains("generateContent") else { return nil }
            let id = name.replacingOccurrences(of: "models/", with: "")
            // Keep vision-capable Gemini chat models; drop embedding, TTS, image-generation and live variants.
            let skip = ["embedding", "tts", "image", "live", "audio", "aqa", "gemma", "transcribe", "translate"]
            guard id.hasPrefix("gemini"), !skip.contains(where: id.contains) else { return nil }
            return id
        }.sorted()
    }

    static func plan(jpeg: Data, key: String, model: String) async throws -> CoachPlan {
        let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty,
              let path = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(path):generateContent")
        else { throw GeminiError.badModel }

        let box: [String: Any] = ["type": "ARRAY", "items": ["type": "NUMBER"]]
        var config: [String: Any] = [
            "responseMimeType": "application/json",
            "responseSchema": [
                "type": "OBJECT",
                "properties": [
                    "shot": ["type": "STRING"],
                    "instruction": ["type": "STRING"],
                    "subject": box,
                    "frame": box,
                    "guide": ["type": "STRING", "enum": GuideKind.allCases.map(\.rawValue)],
                ],
                "required": ["shot", "instruction", "subject", "frame", "guide"],
            ],
        ]
        // Less thinking = faster scans. 2.x models use a token budget; newer ones use a level.
        config["thinkingConfig"] = id.hasPrefix("gemini-2") ? ["thinkingBudget": 0] : ["thinkingLevel": "low"]

        var (data, code) = try await post(url: url, key: key, jpeg: jpeg, config: config)
        if code == 400 {
            // Some models reject the thinking setting; retry once without it.
            config["thinkingConfig"] = nil
            (data, code) = try await post(url: url, key: key, jpeg: jpeg, config: config)
        }
        guard code == 200 else { throw GeminiError.http(code) }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]]
        else { throw GeminiError.badResponse }
        let text = parts.compactMap { $0["text"] as? String }.joined()
        guard let json = text.data(using: .utf8),
              let plan = try? JSONDecoder().decode(CoachPlan.self, from: json),
              plan.subjectRect != nil, plan.frameRect != nil
        else { throw GeminiError.badResponse }
        return plan
    }

    private static func post(url: URL, key: String, jpeg: Data, config: [String: Any]) async throws -> (Data, Int) {
        let body: [String: Any] = [
            "contents": [["parts": [
                ["text": prompt],
                ["inline_data": ["mime_type": "image/jpeg", "data": jpeg.base64EncodedString()]],
            ]]],
            "generationConfig": config,
        ]
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
