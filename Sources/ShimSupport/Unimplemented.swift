/// Stops the process, naming the shim member that has no implementation yet.
///
/// Every declared-but-unimplemented member of a shim module calls this, so a
/// gap shows up as a named trap instead of silent misbehaviour.
@inline(never)
public func unimplemented(
    _ member: StaticString = #function,
    file: StaticString = #fileID,
    line: UInt = #line
) -> Never {
    fatalError("WinSwiftUI: \(member) is not implemented yet (\(file):\(line))")
}
