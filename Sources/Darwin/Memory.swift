import ShimSupport
import WinSDK

// How much memory the process uses: `malloc_zone_statistics` and `task_info`.

// MARK: The heap

/// A heap of its own. There are none: `malloc` has one heap, which nil names.
public struct malloc_zone_t {
    private init() {}
}

/// What a heap holds.
public struct malloc_statistics_t: Sendable, Hashable {
    public var blocks_in_use: UInt32
    public var size_in_use: Int
    /// The most there has been in use, as far as anybody has asked.
    public var max_size_in_use: Int
    /// What the heap has taken from the system.
    public var size_allocated: Int

    public init() { self.init(blocks_in_use: 0, size_in_use: 0, max_size_in_use: 0, size_allocated: 0) }

    public init(blocks_in_use: UInt32, size_in_use: Int, max_size_in_use: Int, size_allocated: Int) {
        self.blocks_in_use = blocks_in_use
        self.size_in_use = size_in_use
        self.max_size_in_use = max_size_in_use
        self.size_allocated = size_allocated
    }
}

/// The most `malloc_zone_statistics` has seen in use.
private nonisolated(unsafe) var mostInUse = 0
private let mostInUseLock = Lock()

/// Tells what the heap of `malloc` holds, in Swift objects too. It walks the
/// heap, and nobody can allocate meanwhile. Memory a library takes from the
/// system itself, or from a heap of its own, is not in it.
public func malloc_zone_statistics(_ zone: UnsafeMutablePointer<malloc_zone_t>!, _ stats: UnsafeMutablePointer<malloc_statistics_t>!) {
    guard zone == nil else { unimplemented("malloc_zone_statistics of one zone") }
    guard let stats, let heap = GetProcessHeap() else { return }
    // Nothing in the walk may allocate: this thread could, inside the lock,
    // but would change what is walked.
    var entry = PROCESS_HEAP_ENTRY(), blocks: UInt32 = 0, size = 0, committed = 0
    HeapLock(heap)
    while HeapWalk(heap, &entry) {
        if entry.wFlags & WORD(PROCESS_HEAP_ENTRY_BUSY) != 0 {
            blocks &+= 1
            size += Int(entry.cbData)
        }
        if entry.wFlags & WORD(PROCESS_HEAP_UNCOMMITTED_RANGE) == 0 { committed += Int(entry.cbData) + Int(entry.cbOverhead) }
    }
    HeapUnlock(heap)
    let most = mostInUseLock.withLock {
        mostInUse = max(mostInUse, size)
        return mostInUse
    }
    stats.pointee = malloc_statistics_t(blocks_in_use: blocks, size_in_use: size, max_size_in_use: most, size_allocated: committed)
}

// MARK: The task

public typealias natural_t = UInt32
public typealias integer_t = Int32
public typealias mach_port_t = UInt32
public typealias task_name_t = mach_port_t
public typealias task_flavor_t = natural_t
public typealias task_info_t = UnsafeMutablePointer<integer_t>
public typealias mach_msg_type_number_t = natural_t
public typealias mach_vm_size_t = UInt64

public let KERN_FAILURE: kern_return_t = 5

/// This process. There are no Mach ports: the name stands for the process in
/// `task_info` and nowhere else.
public let mach_task_self_: mach_port_t = 0x103

/// The kind of `task_vm_info`.
public let TASK_VM_INFO: Int32 = 22

/// What memory a process uses: the members of Darwin's that Windows has an
/// answer to.
public struct task_vm_info: Sendable, Hashable {
    /// The address space the process has taken, used or not.
    public var virtual_size: mach_vm_size_t = 0
    public var page_size: integer_t = 0
    /// What is in memory at the moment.
    public var resident_size: mach_vm_size_t = 0
    public var resident_size_peak: mach_vm_size_t = 0
    /// The memory the process answers for: what it has that no other
    /// process shares, in memory or paged out.
    public var phys_footprint: mach_vm_size_t = 0

    public init() {}
}

public typealias task_vm_info_data_t = task_vm_info

/// Tells about this process. The only flavor is `TASK_VM_INFO`, and
/// `task_info_outCnt` the size of a `task_vm_info` in `natural_t`s.
@discardableResult
public func task_info(
    _ target_task: task_name_t, _ flavor: task_flavor_t, _ task_info_out: task_info_t!,
    _ task_info_outCnt: UnsafeMutablePointer<mach_msg_type_number_t>!
) -> kern_return_t {
    guard flavor == task_flavor_t(TASK_VM_INFO) else { unimplemented("task_info of a flavor other than TASK_VM_INFO") }
    let size = MemoryLayout<task_vm_info>.size
    guard target_task == mach_task_self_, let task_info_out, let task_info_outCnt,
          Int(task_info_outCnt.pointee) * MemoryLayout<natural_t>.size >= size
    else { return KERN_INVALID_ARGUMENT }
    var memory = PROCESS_MEMORY_COUNTERS_EX()
    memory.cb = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size)
    let measured = withUnsafeMutablePointer(to: &memory) {
        $0.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) {
            K32GetProcessMemoryInfo(GetCurrentProcess(), $0, DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size))
        }
    }
    var status = MEMORYSTATUSEX(), system = SYSTEM_INFO()
    status.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
    guard measured, GlobalMemoryStatusEx(&status) else { return KERN_FAILURE }
    GetSystemInfo(&system)
    var info = task_vm_info()
    info.virtual_size = status.ullTotalVirtual - status.ullAvailVirtual
    info.page_size = integer_t(system.dwPageSize)
    info.resident_size = UInt64(memory.WorkingSetSize)
    info.resident_size_peak = UInt64(memory.PeakWorkingSetSize)
    // As `proc_pid_rusage` tells it.
    info.phys_footprint = UInt64(memory.PrivateUsage)
    withUnsafeBytes(of: info) { UnsafeMutableRawPointer(task_info_out).copyMemory(from: $0.baseAddress!, byteCount: size) }
    task_info_outCnt.pointee = mach_msg_type_number_t(size / MemoryLayout<natural_t>.size)
    return KERN_SUCCESS
}
