import Foundation

/// `WSU_TRACE_UPDATE=1` prints one line to standard error for each pass of a
/// host: how long its updates, its layout and its commit took, how many nodes
/// took a value, how many sizes were computed rather than found in a cache,
/// and how often and for how long the platform measured text. The bodies
/// refreshed are named, so that the line says what started the pass.
@MainActor
internal enum _UpdateTrace {
    static let isOn = ProcessInfo.processInfo.environment["WSU_TRACE_UPDATE"] == "1"

    static var applied = 0
    static var measured = 0
    static var textMeasured = 0
    static var textNanoseconds: UInt64 = 0
    static var refreshed: [String] = []
    static var updateNanoseconds: UInt64 = 0
    static var layoutNanoseconds: UInt64 = 0

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func reset() {
        applied = 0; measured = 0; textMeasured = 0; textNanoseconds = 0
        refreshed = []; updateNanoseconds = 0; layoutNanoseconds = 0
    }

    static func report(started: UInt64, commitNanoseconds: UInt64) {
        func ms(_ nanoseconds: UInt64) -> String { String(format: "%.1f", Double(nanoseconds) / 1_000_000) }
        var names = refreshed.prefix(6).joined(separator: ", ")
        if refreshed.count > 6 { names += ", ..." }
        let line = "WinSwiftUI pass \(ms(now() - started)) ms: update \(ms(updateNanoseconds)) (\(applied) nodes; "
            + "refreshed \(names)), layout \(ms(layoutNanoseconds)) (\(measured) sizes, \(textMeasured) text "
            + "measurements in \(ms(textNanoseconds))), commit \(ms(commitNanoseconds))\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}
