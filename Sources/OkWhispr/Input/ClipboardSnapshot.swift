import AppKit

/// A copy of everything on a pasteboard: all items with all their formats, such
/// as images, files, and formatted text.
struct ClipboardSnapshot {

    /// Some apps create their formats only when they are read, which can block.
    /// After this time the remaining formats are skipped.
    private static let maximumReadTime: TimeInterval = 0.3

    private let items: [[(type: NSPasteboard.PasteboardType, data: Data)]]

    init(of pasteboard: NSPasteboard) {
        let deadline = Date(timeIntervalSinceNow: Self.maximumReadTime)
        var skipped = 0
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                guard Date() < deadline else {
                    skipped += 1
                    return nil
                }
                return item.data(forType: type).map { (type, $0) }
            }
        }
        if skipped > 0 {
            AppLogger.log("clipboard is slow to read; \(skipped) format(s) not saved")
        }
    }

    func write(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let copies = items.filter { !$0.isEmpty }.map { formats in
            let item = NSPasteboardItem()
            for format in formats { item.setData(format.data, forType: format.type) }
            return item
        }
        if !copies.isEmpty { pasteboard.writeObjects(copies) }
    }
}
