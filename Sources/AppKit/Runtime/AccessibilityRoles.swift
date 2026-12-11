import WSUPlatform

/// AppKit's accessibility roles as the platform's, which has fewer: each is
/// the platform role assistive technology on Windows reads the same way.
enum _NSAccessibilityRoles {
    static func platformRole(_ role: NSAccessibility.Role?) -> AccessibilityRole {
        guard let role else { return .group }
        switch role {
        case .button, .popUpButton, .menuButton, .disclosureTriangle: return .button
        case .checkBox, .radioButton: return .toggle
        case .slider: return .slider
        case .staticText, .textField, .textArea: return .text
        case .image: return .image
        case .link: return .link
        case .list, .table, .outline: return .list
        case .row, .cell: return .listItem
        default: return .group
        }
    }
}
