import SwiftUI

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Coach.modelKey) private var modelID = GeminiClient.defaultModel
    @State private var key = Keychain.load() ?? ""
    @State private var models: [String] = []
    @State private var loading = false
    @State private var loadError: String?

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Paste API key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Link("Get a key at Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
                } header: {
                    Text("Gemini API key")
                } footer: {
                    Text("Stored in the iOS Keychain on this phone only. A Gemini app subscription does not include API access; create a key in AI Studio.")
                }

                Section {
                    if !models.isEmpty {
                        Picker("Model", selection: $modelID) {
                            ForEach(pickerModels, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    TextField("Model ID", text: $modelID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button {
                        Task { await loadModels() }
                    } label: {
                        HStack {
                            Text(models.isEmpty ? "Load models for this key" : "Reload models")
                            if loading { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(trimmedKey.isEmpty || loading)
                    if let loadError { Text(loadError).font(.footnote).foregroundStyle(.red) }
                } header: {
                    Text("Model")
                } footer: {
                    Text("Default gemini-helium: fast and on the free tier. gemini-3.5-flash-lite is fastest; gemini-4-neon and gemini-4-carbon give the best advice but are slower.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        Keychain.save(trimmedKey)
                        if modelID.trimmingCharacters(in: .whitespaces).isEmpty { modelID = GeminiClient.defaultModel }
                        dismiss()
                    }
                }
            }
            .task { if !trimmedKey.isEmpty { await loadModels() } }
        }
    }

    /// Keeps the current ID selectable even if the list does not contain it.
    private var pickerModels: [String] {
        models.contains(modelID) ? models : [modelID] + models
    }

    private func loadModels() async {
        loading = true
        defer { loading = false }
        do {
            models = try await GeminiClient.listModels(key: trimmedKey)
            loadError = models.isEmpty ? "No usable models for this key." : nil
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
