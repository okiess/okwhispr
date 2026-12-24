import Foundation

/// A pluggable speech-to-text engine.
///
/// The protocol is deliberately small so new engines can be added without touching the recording or UI layers.
protocol Transcriber: AnyObject {
    var name: String { get }
    var isLoaded: Bool { get }

    /// Whether the app has to download a model before this engine can be used.
    var needsDownload: Bool { get }

    /// Progress of a download (0...1), called on the main thread.
    var onProgress: ((Double) -> Void)? { get set }

    /// Ensures the model / recognizer is ready for the language. Downloads the
    /// model on first use where applicable. `language` is an ISO code such as
    /// "de" or "en". Concurrent calls share one load.
    func ensureLoaded(language: String) async throws

    /// Releases the memory of the model. `ensureLoaded` loads it again. Must not
    /// be called during a transcription.
    func unload()

    /// Transcribes a mono Float32 clip. May resample internally.
    /// Returns the transcript (empty string on no speech).
    func transcribe(_ audio: [Float], sampleRate: Int, language: String) async throws -> String
}
