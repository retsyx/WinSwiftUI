import Foundation

// SF Symbols names mapped to glyphs of Segoe Fluent Icons, the system icon
// font of Windows 11, which the platform draws symbol images from.
//
// The two sets were drawn separately and do not correspond one to one: each
// entry is the glyph whose picture is closest to the symbol's. The code
// points are those Microsoft documents for the font ("Segoe Fluent Icons
// font", learn.microsoft.com); the glyph's documented name follows each.
//
// The table starts with every symbol LAD names and adds the common ones
// around them. A name with no entry falls back to the same name without
// ".fill" (a filled variant drawn as its outline), and failing that shows a
// placeholder glyph and prints one line naming the symbol, once.

internal enum _SymbolNames {
    /// SF Symbols name to the glyph's code point.
    static let glyphs: [String: UInt32] = [
        // MARK: Named by LAD
        "arrow.turn.up.right": 0xE7A6,  // Redo
        "arrow.up": 0xE74A,  // Up
        "arrow.up.forward.app": 0xE8A7,  // OpenInNewWindow
        "arrow.up.right.square": 0xE8A7,  // OpenInNewWindow
        "backward.end": 0xE892,  // Previous
        "books.vertical": 0xE8F1,  // Library
        "checkmark": 0xE73E,  // CheckMark
        "checkmark.circle": 0xE930,  // Completed
        "checkmark.circle.fill": 0xEC61,  // CompletedSolid
        "checkmark.shield": 0xF760,  // ShieldTask
        "chevron.down": 0xE70D,  // ChevronDown
        "chevron.up": 0xE70E,  // ChevronUp
        "chevron.up.chevron.down": 0xEC8F,  // ScrollUpDown
        "circle": 0xEA3A,  // CircleRing
        "clock": 0xE917,  // Clock
        "cube": 0xF2AE,  // CubeWithDashedOutline
        "cube.transparent": 0xF2AE,  // CubeWithDashedOutline
        "doc.on.doc": 0xE8C8,  // Copy
        "doc.text": 0xE8A5,  // Document
        "exclamationmark.circle": 0xE783,  // Error
        "exclamationmark.triangle": 0xE7BA,  // Warning
        "eye": 0xE890,  // View
        "eye.slash": 0xED1A,  // Hide
        "forward.end": 0xE893,  // Next
        "grid": 0xF0E2,  // GridView
        "hand.raised": 0xF271,  // PointerHand: the font has no open palm
        "line.3.horizontal": 0xE700,  // GlobalNavButton
        "list.bullet.rectangle": 0xE8FD,  // BulletedList
        "magnifyingglass": 0xE721,  // Search
        "minus.circle": 0xECC9,  // RemoveFrom
        "paperclip": 0xE723,  // Attach
        "pencil": 0xE70F,  // Edit
        "person.crop.circle": 0xE77B,  // Contact
        "photo": 0xE8B9,  // Picture
        "play.fill": 0xF5B0,  // PlaySolid
        "play.square.stack": 0xE786,  // Slideshow
        "scope": 0xE81D,  // Location
        "sparkle": 0xE734,  // FavoriteStar: the font has no lone sparkle
        "square.and.arrow.down": 0xE896,  // Download
        "square.split.diagonal": 0xE89A,  // TwoPage: the font has no diagonal split
        "stop.circle": 0xE71A,  // Stop
        "stop.fill": 0xEE95,  // StopSolid
        "terminal": 0xE756,  // CommandPrompt
        "text.bubble": 0xE8BD,  // Message
        "xmark": 0xE711,  // Cancel
        "xmark.circle": 0xEA39,  // ErrorBadge
        "xmark.circle.fill": 0xEB90,  // StatusErrorFull
        "xmark.shield": 0xF5B4,  // ShieldLock: the font has no crossed shield

        // MARK: Around them
        "chevron.left": 0xE76B,  // ChevronLeft
        "chevron.right": 0xE76C,  // ChevronRight
        "circle.fill": 0xEA3B,  // CircleFill
        "plus": 0xE710,  // Add
        "minus": 0xE738,  // Remove
        "plus.circle": 0xECC8,  // AddTo
        "trash": 0xE74D,  // Delete
        "gear": 0xE713,  // Settings
        "gearshape": 0xE713,  // Settings
        "ellipsis": 0xE712,  // More
        "ellipsis.circle": 0xE712,  // More
        "info.circle": 0xE946,  // Info
        "info.circle.fill": 0xF167,  // InfoSolid
        "questionmark.circle": 0xE897,  // Help
        "star": 0xE734,  // FavoriteStar
        "star.fill": 0xE735,  // FavoriteStarFill
        "sparkles": 0xE734,  // FavoriteStar
        "doc": 0xE8A5,  // Document
        "folder": 0xE8B7,  // Folder
        "folder.badge.plus": 0xE8F4,  // NewFolder
        "list.bullet": 0xE8FD,  // BulletedList
        "square.and.arrow.up": 0xE72D,  // Share
        "square.and.pencil": 0xE70F,  // Edit
        "arrow.down": 0xE74B,  // Down
        "arrow.left": 0xE72B,  // Back
        "arrow.right": 0xE72A,  // Forward
        "arrow.clockwise": 0xE72C,  // Refresh
        "arrow.counterclockwise": 0xE7A7,  // Undo
        "arrow.uturn.backward": 0xE7A7,  // Undo
        "arrow.uturn.forward": 0xE7A6,  // Redo
        "arrowshape.turn.up.left": 0xE97A,  // Reply
        "arrow.triangle.2.circlepath": 0xE895,  // Sync
        "arrow.up.arrow.down": 0xE8CB,  // Sort
        "arrow.up.and.down.and.arrow.left.and.right": 0xE7C2,  // Move
        "arrow.up.left.and.arrow.down.right": 0xE740,  // FullScreen
        "arrow.down.right.and.arrow.up.left": 0xE73F,  // BackToWindow
        "arrow.down.circle": 0xE896,  // Download
        "arrow.up.circle": 0xE898,  // Upload
        "play": 0xE768,  // Play
        "pause": 0xE769,  // Pause
        "stop": 0xE71A,  // Stop
        "backward": 0xE892,  // Previous
        "forward": 0xE893,  // Next
        "shuffle": 0xE8B1,  // Shuffle
        "repeat": 0xE8EE,  // RepeatAll
        "lock": 0xE72E,  // Lock
        "lock.open": 0xE785,  // Unlock
        "link": 0xE71B,  // Link
        "line.3.horizontal.decrease.circle": 0xE71C,  // Filter
        "tag": 0xE8EC,  // Tag
        "flag": 0xE7C1,  // Flag
        "pin": 0xE718,  // Pin
        "bookmark": 0xE8A4,  // Bookmarks
        "heart": 0xEB51,  // Heart
        "heart.fill": 0xEB52,  // HeartFill
        "hand.thumbsup": 0xE8E1,  // Like
        "person": 0xE77B,  // Contact
        "person.circle": 0xE77B,  // Contact
        "person.2": 0xE716,  // People
        "globe": 0xE774,  // Globe
        "cloud": 0xE753,  // Cloud
        "icloud": 0xE753,  // Cloud
        "printer": 0xE749,  // Print
        "chevron.left.forwardslash.chevron.right": 0xE943,  // Code
        "envelope": 0xE715,  // Mail
        "calendar": 0xE787,  // Calendar
        "house": 0xE80F,  // Home
        "clock.arrow.circlepath": 0xE81C,  // History
        "bell": 0xEA8F,  // Ringer
        "speaker.wave.2": 0xE767,  // Volume
        "speaker.slash": 0xE74F,  // Mute
        "mic": 0xE720,  // Microphone
        "camera": 0xE722,  // Camera
        "video": 0xE714,  // Video
        "phone": 0xE717,  // Phone
        "textformat": 0xE8D2,  // Font
        "bold": 0xE8DD,  // Bold
        "italic": 0xE8DB,  // Italic
        "underline": 0xE8DC,  // Underline
        "scissors": 0xE8C6,  // Cut
        "doc.on.clipboard": 0xE77F,  // Paste
        "plus.magnifyingglass": 0xE8A3,  // ZoomIn
        "minus.magnifyingglass": 0xE71F,  // ZoomOut
        "rotate.right": 0xE7AD,  // Rotate
        "crop": 0xE7A8,  // Crop
        "paintpalette": 0xE790,  // Color
        "shield": 0xEA18,  // Shield
        "bolt": 0xE945,  // LightningBolt
        "sun.max": 0xE706,  // Brightness
        "moon": 0xE708,  // QuietHours
        "square": 0xE739,  // Checkbox
        "checkmark.square": 0xE73A,  // CheckboxComposite
        "square.grid.2x2": 0xECA5,  // Tiles
        "sidebar.left": 0xE90C,  // DockLeft
        "sidebar.right": 0xE90D,  // DockRight
        "keyboard": 0xE765,  // KeyboardClassic
        "ruler": 0xED5E,  // Ruler
        "wifi": 0xE701,  // Wifi
        "network": 0xE968,  // Network
        "shippingbox": 0xE7B8,  // Package
        "archivebox": 0xE7B8,  // Package
        "cart": 0xE7BF,  // ShoppingCart
        "location": 0xE81D,  // Location
        "mappin": 0xE707,  // MapPin
        "car": 0xE804,  // Car
        "airplane": 0xE709,  // Airplane
        "doc.viewfinder": 0xE8FE,  // Scan
    ]

    /// Shown for a name with no glyph: Unknown, a question mark in a box,
    /// so that a missing icon is seen and not mistaken for a real one.
    static let placeholder: UInt32 = 0xE9CE

    /// Names already reported as missing.
    @MainActor private static var reported: Set<String> = []

    /// The glyph for an SF Symbols name, written as the platform takes it
    /// ("U+E73E"), and whether the table has one.
    @MainActor
    static func glyph(for name: String) -> (name: String, isKnown: Bool) {
        if let code = codePoint(for: name) { return (glyphName(code), true) }
        if !reported.contains(name) {
            reported.insert(name)
            print("WinSwiftUI: the SF Symbol \"\(name)\" has no glyph in Segoe Fluent Icons yet; a placeholder is shown")
        }
        return (glyphName(placeholder), false)
    }

    /// The code point for a name, with ".fill" dropped when the filled
    /// variant has no entry of its own.
    static func codePoint(for name: String) -> UInt32? {
        if let code = glyphs[name] { return code }
        for suffix in [".fill"] where name.hasSuffix(suffix) {
            return glyphs[String(name.dropLast(suffix.count))]
        }
        if name.contains(".fill.") {
            return glyphs[name.replacingOccurrences(of: ".fill.", with: ".")]
        }
        return nil
    }

    static func glyphName(_ code: UInt32) -> String {
        "U+" + String(code, radix: 16, uppercase: true)
    }
}
