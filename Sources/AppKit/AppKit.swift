// WSUAppKit: stands in for Apple's AppKit.
// Owner: work package 1.5C. This file is the cross-module spine: the class
// names and inheritance that other shim modules refer to. Expand freely, and
// move declarations into other files of this module as it grows.

@_exported import FoundationCompat
@_exported import WSUCoreGraphics
@_exported import WSUQuartzCore

@MainActor open class NSResponder: NSObject {}
@MainActor open class NSView: NSResponder {}
@MainActor open class NSWindow: NSResponder {}
@MainActor open class NSPanel: NSWindow {}
@MainActor open class NSApplication: NSResponder {}
@MainActor open class NSViewController: NSResponder {}
@MainActor open class NSWindowController: NSResponder {}

@MainActor open class NSControl: NSView {}
@MainActor open class NSButton: NSControl {}
@MainActor open class NSTextField: NSControl {}
@MainActor open class NSImageView: NSControl {}
@MainActor open class NSColorWell: NSControl {}
@MainActor open class NSText: NSView {}
@MainActor open class NSTextView: NSText {}
@MainActor open class NSScrollView: NSView {}
@MainActor open class NSSplitView: NSView {}
@MainActor open class NSStackView: NSView {}

@MainActor open class NSSavePanel: NSPanel {}
@MainActor open class NSOpenPanel: NSSavePanel {}
@MainActor open class NSColorPanel: NSPanel {}
@MainActor open class NSAlert: NSObject {}
@MainActor open class NSMenu: NSObject {}
@MainActor open class NSMenuItem: NSObject {}

open class NSColor: NSObject, @unchecked Sendable {}
open class NSColorSpace: NSObject, @unchecked Sendable {}
open class NSImage: NSObject, @unchecked Sendable {}
open class NSFont: NSObject, @unchecked Sendable {}
open class NSEvent: NSObject {}
open class NSCursor: NSObject {}
open class NSPasteboard: NSObject {}
open class NSScreen: NSObject {}
open class NSBezierPath: NSObject {}
open class NSGraphicsContext: NSObject {}
open class NSAppearance: NSObject {}
open class NSTrackingArea: NSObject {}
open class NSWorkspace: NSObject {}
