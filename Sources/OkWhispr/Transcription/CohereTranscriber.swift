import Foundation
import CohereTranscribeASR
import MLX
import OkWhisprCore

/// Local, fully-offline speech-to-text using the Cohere Transcribe 2B model
/// run on Apple Silicon through MLX. This is the default engine.
///
/// The model (~1.6 GB for the INT5 variant) is downloaded from Hugging Face on
/// first use and cached by the library. After that, everything runs on-device
/// with no network and no telemetry.
final class CohereTranscriber: Transcriber, @unchecked Sendable {

    let name: String
    private let variant: CohereVariant
    private let model = SharedLoad<CohereVariant, CohereTranscribeModel>()
    private let queue = DispatchQueue(label: "com.inceedo.okwhispr.cohere")

    /// Progress of the model download (0.0 - 1.0), on the main thread.
    var onProgress: ((Double) -> Void)?

    init(variant: CohereVariant) {
        self.variant = variant
        self.name = "Cohere Transcribe 2B (\(variant.rawValue))"
    }

    var isLoaded: Bool { model.value != nil }

    var needsDownload: Bool { !isLoaded && !ModelStorage.isDownloaded(variant) }

    /// Loads the model into memory, and downloads it before if necessary. The
    /// language does not matter here; it is passed with every transcription.
    func ensureLoaded(language: String) async throws {
        let modelId = Self.modelId(for: variant)
        _ = try await model.load(variant) { [weak self] in
            try await Self.load(modelId) { progress in
                DispatchQueue.main.async { self?.onProgress?(progress) }
            }
        }
    }

    func unload() {
        model.reset()
        // MLX keeps released buffers for reuse, up to 2 GB.
        queue.async { Memory.clearCache() }
    }

    /// The files on disk always win. With `offlineMode: false` the library asks
    /// Hugging Face on every load, which takes minutes without a connection and
    /// fails when the server reports an error.
    private static func load(
        _ modelId: String, onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> CohereTranscribeModel {
        do {
            let model = try await CohereTranscribeModel.load(modelId, offlineMode: true)
            AppLogger.log("Cohere model loaded from disk: \(modelId)")
            return model
        } catch {
            AppLogger.log("Cohere model is not complete on disk, downloading \(modelId) (\(error))")
        }
        let model = try await CohereTranscribeModel.load(modelId, offlineMode: false, progressHandler: onProgress)
        AppLogger.log("Cohere model downloaded and loaded: \(modelId)")
        return model
    }

    /// Transcribes a mono Float32 clip. Inference runs on a private serial
    /// queue so it never blocks the main thread and clips are processed
    /// one at a time (dictation is sequential, hold-to-talk).
    func transcribe(_ audio: [Float], sampleRate: Int, language: String) async throws -> String {
        guard let model = model.value else {
            throw TranscriberError.unavailable("Cohere model is not loaded yet.")
        }
        return await withCheckedContinuation { continuation in
            queue.async {
                let text = model.transcribe(audio: audio, sampleRate: sampleRate, language: language)
                continuation.resume(returning: text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    /// Maps our variant enum to the library's published Hugging Face model ID.
    static func modelId(for variant: CohereVariant) -> String {
        let lib: CohereTranscribeVariant = switch variant {
        case .fp16: .fp16
        case .int5: .int5
        case .int8: .int8
        }
        return lib.modelId
    }
}
