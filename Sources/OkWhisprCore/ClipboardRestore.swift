import Foundation

/// Decides when the clipboard gets its previous content back after a paste.
public struct ClipboardRestore<Snapshot> {

    private struct Pending {
        let snapshot: Snapshot
        /// Change count right after the app's own write.
        let changeCount: Int
        let token: Int
    }

    private var pending: Pending?
    private var lastToken = 0

    public init() {}

    /// The content to restore later. If the previous paste is not restored yet,
    /// the clipboard still holds a transcript, so the older snapshot is kept.
    public func snapshot(currentChangeCount: Int, take: () -> Snapshot) -> Snapshot {
        if let pending, pending.changeCount == currentChangeCount { return pending.snapshot }
        return take()
    }

    /// Call after writing the transcript. Returns the token for `finish`.
    public mutating func didWrite(replacing snapshot: Snapshot, changeCount: Int) -> Int {
        lastToken += 1
        pending = Pending(snapshot: snapshot, changeCount: changeCount, token: lastToken)
        return lastToken
    }

    /// Returns what has to be restored now. Nil if a newer paste takes care of it
    /// or if the user has copied something in the meantime.
    public mutating func finish(_ token: Int, currentChangeCount: Int) -> Snapshot? {
        guard let pending, pending.token == token else { return nil }
        self.pending = nil
        return pending.changeCount == currentChangeCount ? pending.snapshot : nil
    }
}
