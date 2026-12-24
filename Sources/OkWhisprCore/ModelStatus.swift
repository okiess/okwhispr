import Foundation

/// What the user sees about the speech model.
public enum ModelStatus: Equatable, Sendable {
    /// The model is not on disk. It is downloaded on the next use.
    case notDownloaded
    /// `progress` (0...1) is only known during a download.
    case loading(progress: Double?)
    case ready
    /// Released from memory after a pause. The next key press loads it again, so
    /// for the user it is as good as ready.
    case unloaded
    case failed(String)
}

/// Keeps the status consistent when loads overlap, for example after the user
/// switched the engine during a download. Only the newest load counts.
public struct ModelStatusTracker: Sendable {

    public typealias Load = Int

    public private(set) var status: ModelStatus = .loading(progress: nil)
    private var lastLoad: Load = 0
    private var isLoading = false

    public init() {}

    public mutating func begin() -> Load {
        lastLoad += 1
        isLoading = true
        status = .loading(progress: nil)
        return lastLoad
    }

    /// Late progress of a finished or outdated load is ignored.
    public mutating func progress(_ value: Double, of load: Load) {
        guard isLoading, load == lastLoad else { return }
        status = .loading(progress: min(max(value, 0), 1))
    }

    public mutating func finish(_ load: Load) {
        end(load, with: .ready)
    }

    public mutating func fail(_ load: Load, message: String) {
        end(load, with: .failed(message))
    }

    /// The active model was deleted. A running load no longer counts.
    public mutating func modelDeleted() {
        lastLoad += 1
        isLoading = false
        status = .notDownloaded
    }

    /// The model was released from memory. Only a ready model can be.
    public mutating func unload() {
        if status == .ready { status = .unloaded }
    }

    private mutating func end(_ load: Load, with result: ModelStatus) {
        guard isLoading, load == lastLoad else { return }
        isLoading = false
        status = result
    }
}
