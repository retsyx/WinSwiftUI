// Type identification: `CFGetTypeID` and the `CF...GetTypeID` functions.
//
// The main use in Mac code is telling a Boolean from a number after JSON
// decoding: `CFGetTypeID(number) != CFBooleanGetTypeID()`. On macOS an
// `NSNumber` made from a `Bool` is a `CFBoolean`. Windows Foundation keeps
// that distinction too: a Boolean `NSNumber` is an instance of its own
// private class, which is how it is recognised here.

/// The identifiers handed out below. Their values mean nothing beyond being
/// distinct; on macOS they are assigned at run time and are not stable either.
private enum TypeIdentifier: CFTypeID {
    case unknown = 1
    case string = 7
    case array = 19
    case dictionary = 18
    case data = 20
    case null = 16
    case boolean = 21
    case number = 22
    case date = 42
    case url = 29
    case error = 27
}

/// The private class Foundation uses for Boolean numbers, if it has one.
private let booleanClass: AnyClass? = {
    let sample: AnyClass = type(of: NSNumber(value: true))
    return sample == NSNumber.self ? nil : sample
}()

/// Whether a number holds a Boolean and not an integer or a real.
private func isBoolean(_ number: NSNumber) -> Bool {
    if let booleanClass { return type(of: number) == booleanClass }
    // A Foundation without a Boolean class stores a Boolean as a C `char`.
    return number.objCType.pointee == CChar(UInt8(ascii: "c")) && number.objCType[1] == 0
}

/// The type identifier of a Core Foundation object.
public func CFGetTypeID(_ cf: CFTypeRef!) -> CFTypeID {
    let identifier: TypeIdentifier
    switch cf {
    case let number as NSNumber: identifier = isBoolean(number) ? .boolean : .number
    case is NSString: identifier = .string
    case is NSArray: identifier = .array
    case is NSDictionary: identifier = .dictionary
    case is NSData: identifier = .data
    case is NSNull: identifier = .null
    case is NSDate: identifier = .date
    case is NSURL: identifier = .url
    case is NSError: identifier = .error
    default: identifier = .unknown
    }
    return identifier.rawValue
}

/// The type identifier of `CFBoolean`.
public func CFBooleanGetTypeID() -> CFTypeID { TypeIdentifier.boolean.rawValue }
/// The type identifier of `CFNumber`.
public func CFNumberGetTypeID() -> CFTypeID { TypeIdentifier.number.rawValue }
/// The type identifier of `CFString`.
public func CFStringGetTypeID() -> CFTypeID { TypeIdentifier.string.rawValue }
/// The type identifier of `CFArray`.
public func CFArrayGetTypeID() -> CFTypeID { TypeIdentifier.array.rawValue }
/// The type identifier of `CFDictionary`.
public func CFDictionaryGetTypeID() -> CFTypeID { TypeIdentifier.dictionary.rawValue }
/// The type identifier of `CFData`.
public func CFDataGetTypeID() -> CFTypeID { TypeIdentifier.data.rawValue }
/// The type identifier of `CFNull`.
public func CFNullGetTypeID() -> CFTypeID { TypeIdentifier.null.rawValue }
/// The type identifier of `CFDate`.
public func CFDateGetTypeID() -> CFTypeID { TypeIdentifier.date.rawValue }
/// The type identifier of `CFURL`.
public func CFURLGetTypeID() -> CFTypeID { TypeIdentifier.url.rawValue }

/// The value of a `CFBoolean`.
public func CFBooleanGetValue(_ boolean: CFBoolean!) -> Bool {
    boolean.boolValue
}
