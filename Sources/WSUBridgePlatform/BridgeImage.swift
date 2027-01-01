import CWSUBridge
import Foundation
import WSUPlatform

/// An image of the bridge. Images, like paths and fonts, may be made, read
/// and released on any thread, so this one releases its handle in its deinit,
/// and its size, pixels and encoded forms are the bridge's own, asked on
/// whichever thread wants them: the bridge keeps an image's pixels unchanged
/// from the moment it is made, and reads them without any object of WinUI's.
@MainActor
public final class BridgeImage: PlatformImage {
    /// The bridge's handle; the image owns one reference. It never changes,
    /// and what the bridge reads through it is any thread's.
    public nonisolated(unsafe) let handle: OpaquePointer
    private var templateFlag: Bool

    /// Takes over the caller's reference to `handle`.
    init(handle: OpaquePointer, isTemplate: Bool) {
        self.handle = handle
        templateFlag = isTemplate
    }

    nonisolated deinit {
        releaseAnyThreadHandle(handle)
    }

    public var isTemplate: Bool {
        get { templateFlag }
        set {
            templateFlag = newValue
            bridge.wsu_image_set_template(handle, newValue)
        }
    }

    public nonisolated var size: CGSize { CGSize(bridge.wsu_image_size(handle)) }

    private final class PixelReceiver {
        var bitmap: PlatformBitmap?
    }

    /// The pixels, as BGRA8 premultiplied, at the image's own scale.
    public nonisolated var pixels: PlatformBitmap? {
        let receiver = PixelReceiver()
        let context = PendingCallbacks.register(receiver)
        defer { PendingCallbacks.withdraw(context) }
        let status = bridge.wsu_image_read_pixels(handle, { context, pixels, width, height, bytesPerRow in
            guard let receiver = PendingCallbacks.peek(context, as: PixelReceiver.self), let pixels else { return }
            receiver.bitmap = PlatformBitmap(width: Int(width), height: Int(height), bytesPerRow: Int(bytesPerRow),
                                             data: Data(bytes: pixels, count: Int(bytesPerRow) * Int(height)))
        }, context)
        guard status == 0, var bitmap = receiver.bitmap else { return nil }
        let points = Double(size.width)
        bitmap.scale = points > 0 ? Double(bitmap.width) / points : 1
        return bitmap
    }

    private final class DataReceiver {
        var data: Data?
    }

    public nonisolated func encoded(as type: String, quality: Double) -> Data? {
        let receiver = DataReceiver()
        let context = PendingCallbacks.register(receiver)
        defer { PendingCallbacks.withdraw(context) }
        let status = type.withCString { type in
            bridge.wsu_image_encode(handle, type, quality, { context, bytes, length in
                guard let receiver = PendingCallbacks.peek(context, as: DataReceiver.self) else { return }
                receiver.data = bytes.map { Data(bytes: $0, count: length) } ?? Data()
            }, context)
        }
        return status == 0 ? receiver.data : nil
    }
}

/// The system clipboard. The bridge maps uniform type identifiers to
/// Windows clipboard formats: text, file URLs, PNG, HTML and RTF to the
/// standard ones, anything else to a registered format of the same name.
@MainActor
final class BridgeClipboard: PlatformClipboard {
    func set(_ items: [DataItem]) {
        let arena = CallArena()
        let status = withExtendedLifetime(arena) {
            bridge.wsu_clipboard_set(arena.dataItems(items), Int32(items.count))
        }
        if status != 0 {
            // The protocol has no way to report it: say so where a developer looks.
            FileHandle.standardError.write("WinSwiftUI: the clipboard could not be set: \(bridgeLastError())\n"
                .data(using: .utf8)!)
        }
    }

    var changeCount: UInt64 { bridge.wsu_clipboard_change_count() }

    var types: [String] {
        let count = bridge.wsu_clipboard_type_count()
        var result: [String] = []
        for index in 0..<max(0, count) {
            // Each string is valid until the next bridge call: copy it at once.
            guard let type = bridge.wsu_clipboard_type(index) else { break }
            result.append(String(cString: type))
        }
        return result
    }

    func hasType(_ type: String) -> Bool {
        type.withCString { bridge.wsu_clipboard_has_type($0) }
    }

    private final class Receiver {
        var data: Data?
    }

    func data(forType type: String) -> Data? {
        let receiver = Receiver()
        let context = PendingCallbacks.register(receiver)
        defer { PendingCallbacks.withdraw(context) }
        let status = type.withCString { type in
            bridge.wsu_clipboard_read(type, { context, bytes, length in
                guard let receiver = PendingCallbacks.peek(context, as: Receiver.self), let bytes else { return }
                receiver.data = Data(bytes: bytes, count: length)
            }, context)
        }
        return status == 0 ? receiver.data : nil
    }
}
