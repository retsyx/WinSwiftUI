// Foundation classes that AppKit lets a pasteboard write.

extension NSString: NSPasteboardWriting {
    /// A string is written as plain text.
    public func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.string]
    }

    public func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .string ? self : nil
    }
}

extension NSURL: NSPasteboardWriting {
    /// A URL is written as a URL and as its text; a file URL is also written
    /// as a file URL, which comes first.
    public func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        isFileURL ? [.fileURL, .URL, .string] : [.URL, .string]
    }

    public func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        switch type {
        case .fileURL where isFileURL: return absoluteString
        case .URL, .string: return absoluteString
        default: return nil
        }
    }
}
