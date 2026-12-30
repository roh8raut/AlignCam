import Foundation

/// Runs one Gemini scan when the user taps Scan, then hands the subject to on-device tracking.
@MainActor
final class Coach: ObservableObject {
    @Published private(set) var plan: CoachPlan?
    @Published private(set) var scanSubject: CGRect?
    @Published private(set) var isScanning = false
    @Published var error: String?

    static let modelKey = "modelID"

    func scan(camera: CameraService) async {
        guard !isScanning else { return }
        guard let key = Keychain.load(), !key.isEmpty else { error = GeminiError.noKey.errorDescription; return }
        let model = UserDefaults.standard.string(forKey: Self.modelKey) ?? GeminiClient.defaultModel
        isScanning = true
        defer { isScanning = false }
        do {
            let jpeg = try await camera.snapshotJPEG()
            let result = try await GeminiClient.plan(jpeg: jpeg, key: key, model: model)
            guard let subject = result.subjectRect else { throw GeminiError.badResponse }
            plan = result
            scanSubject = subject
            camera.startTracking(subject)
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Scan failed: \(error.localizedDescription)"
        }
    }

    func clear(camera: CameraService) {
        plan = nil
        scanSubject = nil
        camera.stopTracking()
    }
}
