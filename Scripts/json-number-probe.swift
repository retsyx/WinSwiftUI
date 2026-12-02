// How Windows Foundation writes numbers in JSON, against how Apple's does.
// Docs/mac-file-semantics.md, "Numbers in JSON", reports what it printed.
//
// Built with swiftc against Windows Foundation alone, without the shim:
//
//     . .\Scripts\env.ps1
//     swiftc Scripts\json-number-probe.swift -o $env:TEMP\json-number-probe.exe
//     & $env:TEMP\json-number-probe.exe
//
// Apple's `JSONSerialization` writes a floating-point number with
// `snprintf(buffer, size, "%0.*g", DBL_DECIMAL_DIG, [number doubleValue])`
// (Itai Ferber of Apple's Foundation team, swift-corelibs-foundation issue
// 3727, formerly SR-7195), so the column "`%.17g`" is what a Mac writes. The
// probe touches no file.

import Foundation
import WinSDK

func serialized(_ value: Any) -> String {
    do {
        return String(decoding: try JSONSerialization.data(withJSONObject: [value]), as: UTF8.self)
    } catch {
        return "throws \((error as NSError).domain) \((error as NSError).code)"
    }
}

func encoded<Value: Encodable>(_ value: Value) -> String {
    do {
        return String(decoding: try JSONEncoder().encode([value]), as: UTF8.self)
    } catch {
        return "throws \(error)"
    }
}

/// `%.17g` through the C runtime.
func cFormatted(_ value: Double) -> String {
    var buffer = [CChar](repeating: 0, count: 64)
    _ = withVaList([value]) { vsnprintf(&buffer, buffer.count, "%.17g", $0) }
    return String(cString: buffer)
}

print("| Value | `JSONSerialization` | `%.17g` (the C runtime) | `String(format: \"%.17g\")` | `JSONEncoder` |")
print("| --- | --- | --- | --- | --- |")
let doubles: [(String, Double)] = [
    ("0.1", 0.1), ("4.18", 4.18), ("1.0", 1.0), ("-0.0", -0.0), ("0.0", 0.0), ("100.0", 100.0), ("123.456", 123.456),
    ("1e16", 1e16), ("1e17", 1e17), ("1.5e300", 1.5e300), ("0.0001", 0.0001), ("0.00001", 0.00001), ("1e-7", 1e-7),
    ("5e-324", 5e-324), ("Double.greatestFiniteMagnitude", .greatestFiniteMagnitude), ("2.0 / 3.0", 2.0 / 3.0),
    ("-12.5", -12.5), ("9007199254740993.0", 9007199254740993.0),
]
for (label, value) in doubles {
    print("| `\(label)` (Double) | `\(serialized(value))` | `\(cFormatted(value))` | `\(String(format: "%.17g", value))` | `\(encoded(value))` |")
}
for (label, value) in [("7.6", Float(7.6)), ("0.1", Float(0.1)), ("1.0", Float(1.0))] {
    print("| `\(label)` (Float) | `\(serialized(value))` | `\(cFormatted(Double(value)))` | | `\(encoded(value))` |")
}
print("| `0.1` (CGFloat) | `\(serialized(CGFloat(0.1)))` | | | |")
print("| `NSNumber(value: 0.1)` | `\(serialized(NSNumber(value: 0.1)))` | | | |")
print("| `NSNumber(value: Float(7.6))` | `\(serialized(NSNumber(value: Float(7.6))))` | | | |")
print("| `NSNumber(value: 3)` | `\(serialized(NSNumber(value: 3)))` | | | |")
print("| `NSNumber(value: true)` | `\(serialized(NSNumber(value: true)))` | | | |")
print("| `true` | `\(serialized(true))` | | | `\(encoded(true))` |")
print("| `Int.max` | `\(serialized(Int.max))` | | | `\(encoded(Int.max))` |")
print("| `UInt64.max` | `\(serialized(UInt64.max))` | | | `\(encoded(UInt64.max))` |")
print("| `Int8(-5)` | `\(serialized(Int8(-5)))` | | | |")
print("| `Decimal(string: \"7.6\")` | `\(serialized(Decimal(string: "7.6")!))` | | | `\(encoded(Decimal(string: "7.6")!))` |")
print("| `NSDecimalNumber(string: \"0.1\")` | `\(serialized(NSDecimalNumber(string: "0.1")))` | | | |")
print("| `Double.nan` | `\(serialized(Double.nan))` | | | |")
print("| `Double.infinity` | `\(serialized(Double.infinity))` | | | |")
print("")
print("objCType of NSNumber(value: 0.1), Float, 3, true: " +
    [NSNumber(value: 0.1), NSNumber(value: Float(0.1)), NSNumber(value: 3), NSNumber(value: true)]
        .map { String(cString: $0.objCType) }.joined(separator: ", "))
print("pretty-printed: \(String(decoding: try JSONSerialization.data(withJSONObject: ["a": 0.5, "b": [1, 2]], options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))")
print("a private-use character in a string: \(String(decoding: try JSONSerialization.data(withJSONObject: ["\u{F8FF}x"]), as: UTF8.self))")
