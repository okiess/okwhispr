import Foundation

/// Loads a value once, even if several callers ask for it at the same time.
///
/// A failed load is forgotten, so the next caller tries again. Asking for a
/// different key replaces the value.
public final class SharedLoad<Key: Equatable & Sendable, Value: Sendable>: @unchecked Sendable {

    private struct Load {
        let id: Int
        let key: Key
        let task: Task<Value, Error>
    }

    private let lock = NSLock()
    private var current: Load?
    private var loaded: (id: Int, value: Value)?
    private var lastID = 0

    public init() {}

    /// The value, if a load has completed.
    public var value: Value? { lock.withLock { loaded?.value } }

    /// Forgets the value. A load that is still running no longer counts.
    public func reset() {
        lock.withLock {
            current = nil
            loaded = nil
        }
    }

    public func load(_ key: Key, using operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let load = lock.withLock { () -> Load in
            if let current, current.key == key { return current }
            lastID += 1
            loaded = nil
            let new = Load(id: lastID, key: key, task: Task { try await operation() })
            current = new
            return new
        }
        do {
            let value = try await load.task.value
            lock.withLock {
                if current?.id == load.id { loaded = (load.id, value) }
            }
            return value
        } catch {
            lock.withLock {
                if current?.id == load.id { current = nil }
            }
            throw error
        }
    }
}
