import WinSDK

// `sysctlbyname`: facts of the system by name, for the names Windows has an
// answer to.

/// Copies a fact of the system to `oldp`, which `oldlenp` says the room of,
/// and sets `oldlenp` to its size. With no `oldp` it only sets the size.
///
/// The names there are: `hw.memsize`, a 64-bit number of bytes; `hw.ncpu`,
/// `hw.logicalcpu`, `hw.physicalcpu` and `kern.hv_vmm_present`, 32-bit
/// numbers. The last is whether Windows runs in a virtual machine: a
/// hypervisor that Windows itself brings along does not count.
///
/// Fails with `ENOENT` for any other name, with `ENOMEM` when there is not
/// enough room, after filling what there is, and with `EPERM` for a new
/// value: none of these can be set.
@discardableResult
public func sysctlbyname(
    _ name: UnsafePointer<CChar>!, _ oldp: UnsafeMutableRawPointer!, _ oldlenp: UnsafeMutablePointer<Int>!,
    _ newp: UnsafeMutableRawPointer!, _ newlen: Int
) -> Int32 {
    guard let name else { return fail(EFAULT) }
    let value: Int64, size: Int
    switch String(cString: name) {
    case "hw.memsize": (value, size) = (SystemControl.memory, 8)
    case "hw.ncpu", "hw.logicalcpu": (value, size) = (Int64(GetActiveProcessorCount(WORD(ALL_PROCESSOR_GROUPS))), 4)
    case "hw.physicalcpu": (value, size) = (SystemControl.cores, 4)
    case "kern.hv_vmm_present": (value, size) = (SystemControl.isVirtualMachine ? 1 : 0, 4)
    default: return fail(ENOENT)
    }
    guard newp == nil, newlen == 0 else { return fail(EPERM) }
    guard let oldlenp else { return oldp == nil ? 0 : fail(EFAULT) }
    guard let oldp else {
        oldlenp.pointee = size
        return 0
    }
    // The low bytes come first, so four of them are the 32-bit number.
    let copied = min(max(oldlenp.pointee, 0), size)
    withUnsafeBytes(of: value) { oldp.copyMemory(from: $0.baseAddress!, byteCount: copied) }
    oldlenp.pointee = copied
    return copied == size ? 0 : fail(ENOMEM)
}

private enum SystemControl {
    /// The memory in the computer, as `ProcessInfo.physicalMemory` gives it,
    /// or where the firmware does not say, what Windows has to work with.
    static var memory: Int64 {
        var kilobytes: ULONGLONG = 0
        if GetPhysicallyInstalledSystemMemory(&kilobytes) { return Int64(clamping: kilobytes) << 10 }
        var status = MEMORYSTATUSEX()
        status.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        return GlobalMemoryStatusEx(&status) ? Int64(clamping: status.ullTotalPhys) : 0
    }

    static let cores: Int64 = {
        var length: DWORD = 0
        GetLogicalProcessorInformationEx(RelationProcessorCore, nil, &length)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(Int(length), 1), alignment: 8)
        defer { buffer.deallocate() }
        let first = buffer.assumingMemoryBound(to: SYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX.self)
        guard GetLogicalProcessorInformationEx(RelationProcessorCore, first, &length) else { return 1 }
        // One entry a core, each beginning with its kind and its size.
        var count: Int64 = 0, offset = 0
        while offset + 8 <= Int(length) {
            let size = Int(buffer.load(fromByteOffset: offset + 4, as: DWORD.self))
            guard size > 0 else { break }
            count += 1
            offset += size
        }
        return max(count, 1)
    }()

    /// Whether the computer is a virtual one. Windows may run on a
    /// hypervisor of its own on a real computer, which then says that this
    /// Windows may make virtual machines; a guest may not.
    static let isVirtualMachine: Bool = {
        typealias Query = @convention(c) (Int32, UnsafeMutableRawPointer?, ULONG, UnsafeMutablePointer<ULONG>?) -> NTSTATUS
        let query = "ntdll.dll".withCString(encodedAs: UTF16.self) {
            GetProcAddress(GetModuleHandleW($0), "NtQuerySystemInformation").map { unsafeBitCast($0, to: Query.self) }
        }
        // SystemHypervisorDetailInformation: seven answers of the CPUID
        // instruction, four words each. The first has the hypervisor's
        // highest question, the fourth its features and, in the second word,
        // what this partition may do: bit 0 is making partitions.
        var answers = [UInt32](repeating: 0, count: 28)
        guard let query, query(159, &answers, ULONG(answers.count * 4), nil) >= 0 else { return false }
        return answers[0] != 0 && answers[13] & 1 == 0
    }()
}
