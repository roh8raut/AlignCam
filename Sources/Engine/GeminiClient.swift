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
    - guide: the one composition rule that fits THIS scene best. Judge it from the image:
      thirds for general scenes with a subject off center, golden (spiral) for a subject with a clear curve or a
      focal point with space to flow into, diagonal for strong leading lines or slanted structures, center for a
      single bold subject or a tunnel, symmetry for reflections and mirrored architecture.
    - exposure: exposure compensation in EV from -2 to 2 that suits this scene (0 if it is already right).
      Lower it for bright skies or highlights, raise it for dark or backlit subjects.
    - tips: up to 3 tips a pro camera operator would give for THIS scene, max 12 words each.
      Cover camera height or angle, light direction, and a composition rule (thirds, leading lines,
      headroom, clean background, foreground depth, framing). No generic advice.
    - filter: the filter that suits the scene's light and mood: \(PhotoFilter.allCases.map(\.rawValue).joined(separator: ", ")).
      Use none if the natural look is best.
    Boxes are [ymin, xmin, ymax, xmax] normalized to 0-1000.
    """

    /// Extra lines for what the user chose before scanning.
    private static func extras(subject r: CGRect?, emphasis: Emphasis, video: Bool) -> String {
        var s = ""
        if video {
            s += """

            This is for VIDEO. The user starts recording on `frame`, then moves the phone. So `frame` is the START framing.
            - move: the one camera move that suits the scene: pan_right, pan_left, tilt_up, tilt_down, push_in, pull_out, or hold for a still shot.
              Prefer pan_right (left to right) unless the scene clearly suits another move.
            - Place the subject so the move reveals the scene. For pan_right, start with the subject on the left third.
            - instruction: how to do the move (speed, path), max 10 words.
            - tips: steadiness and motion tips for THIS scene (elbows in, slow pan, walk on heels), max 12 words each.
            """
        }
        if let r {
            let v = [r.minY, r.minX, r.maxY, r.maxX].map { Int($0 * 1000) }
            s += "\nThe user picked the main subject. Use exactly this box as `subject`: \(v)."
        }
        switch emphasis {
        case .person: s += "\nThe user wants the PERSON emphasized: make the person the subject and frame them prominently."
        case .background: s += "\nThe user wants the BACKGROUND emphasized: frame the setting wide and keep any person small within it."
        case .auto: break
        }
        return s
    }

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

    static func plan(jpeg: Data, key: String, model: String, subjectHint: CGRect? = nil, emphasis: Emphasis = .auto, video: Bool = false) async throws -> CoachPlan {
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
                    "exposure": ["type": "NUMBER"],
                    "tips": ["type": "ARRAY", "items": ["type": "STRING"]],
                    "filter": ["type": "STRING", "enum": PhotoFilter.allCases.map(\.rawValue)],
                    "move": ["type": "STRING", "enum": CameraMove.allCases.map(\.rawValue)],
                ],
                "required": ["shot", "instruction", "subject", "frame", "guide", "exposure", "tips", "filter"],
            ],
        ]
        // Less thinking = faster scans. 2.x models use a token budget; newer ones use a level.
        config["thinkingConfig"] = id.hasPrefix("gemini-2") ? ["thinkingBudget": 0] : ["thinkingLevel": "low"]

        var (data, code) = try await post(url: url, key: key, jpeg: jpeg, config: config, extra: extras(subject: subjectHint, emphasis: emphasis, video: video))
        if code == 400 {
            // Some models reject the thinking setting; retry once without it.
            config["thinkingConfig"] = nil
            (data, code) = try await post(url: url, key: key, jpeg: jpeg, config: config, extra: extras(subject: subjectHint, emphasis: emphasis, video: video))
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

    private static func post(url: URL, key: String, jpeg: Data, config: [String: Any], extra: String) async throws -> (Data, Int) {
        let body: [String: Any] = [
            "contents": [["parts": [
                ["text": prompt + extra],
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
