// WSUCoreFoundation: stands in for Apple's CoreFoundation module.
//
// Windows Foundation ships no CoreFoundation module. CF types here alias their
// Foundation counterparts, so that a bridging cast such as `data as CFData`
// reduces to `data as NSData`, which the toolchain supports.
// Owner: work package 1.5A. This file is the cross-module spine; expand freely.

@_exported import Foundation

/// A reference to any Core Foundation object.
public typealias CFTypeRef = AnyObject
/// Identifies the class of a Core Foundation object.
public typealias CFTypeID = UInt
public typealias CFIndex = Int
public typealias CFOptionFlags = UInt
public typealias CFHashCode = UInt
public typealias CFTimeInterval = Double
public typealias CFAbsoluteTime = Double
public typealias CFString = NSString
public typealias CFMutableString = NSMutableString
public typealias CFData = NSData
public typealias CFMutableData = NSMutableData
public typealias CFDictionary = NSDictionary
public typealias CFMutableDictionary = NSMutableDictionary
public typealias CFArray = NSArray
public typealias CFMutableArray = NSMutableArray
public typealias CFURL = NSURL
public typealias CFNumber = NSNumber
public typealias CFBoolean = NSNumber
public typealias CFNull = NSNull
public typealias CFDate = NSDate
public typealias CFError = NSError
public typealias CFAttributedString = NSAttributedString
public typealias CFMutableAttributedString = NSMutableAttributedString

/// A memory allocator. Swift manages memory here, so the only allocator is
/// the default one and passing it changes nothing.
public final class CFAllocator: @unchecked Sendable {
    fileprivate init() {}
}

/// The default allocator; the same as passing nil.
public let kCFAllocatorDefault: CFAllocator! = CFAllocator()

/// The Boolean true value.
public let kCFBooleanTrue: CFBoolean! = NSNumber(value: true)
/// The Boolean false value.
public let kCFBooleanFalse: CFBoolean! = NSNumber(value: false)
/// The singleton null value.
public let kCFNull: CFNull! = NSNull()

/// `CFRange`: a location and a length.
public struct CFRange: Sendable, Hashable {
    public var location: CFIndex
    public var length: CFIndex

    public init() {
        location = 0
        length = 0
    }

    public init(location: CFIndex, length: CFIndex) {
        self.location = location
        self.length = length
    }
}

/// Makes a range from a location and a length.
public func CFRangeMake(_ loc: CFIndex, _ len: CFIndex) -> CFRange {
    CFRange(location: loc, length: len)
}

/// The current time in seconds since the reference date, 1 January 2001.
public func CFAbsoluteTimeGetCurrent() -> CFAbsoluteTime {
    Date.timeIntervalSinceReferenceDate
}
