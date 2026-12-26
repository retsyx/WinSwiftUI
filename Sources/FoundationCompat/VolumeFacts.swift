// The volume an item is on, and iCloud's part in it: more of what
// `URL.resourceValues(forKeys:)` answers itself (FileFacts.swift).
//
// Windows Foundation leaves the name, the identity and the place of a volume
// out. A volume's identity is that of its file system: the serial number
// Windows gave it when it was formatted, which stays with it at another drive
// letter and in another computer, as a Mac's volume UUID does.

import WinSDK

/// The volume an item is on.
struct _WSUVolumeFacts {
    /// Where it is: a drive, or the folder it is mounted in.
    var url: URL
    /// The name the user gave it, or its drive letter when it has none.
    var name: String?
    /// Nil for a network volume, which has no lasting identity.
    var uuid: String?
    var isLocal: Bool

    static let keys: Set<URLResourceKey> = [
        .volumeURLKey, .volumeNameKey, .volumeLocalizedNameKey, .volumeUUIDStringKey, .volumeIsLocalKey,
    ]

    /// The volume of the item at a path. Nil if there is none, or nothing in the drive.
    init?(ofItemAtPath path: String) {
        guard let root = Self.root(ofItemAtPath: path) else { return nil }
        self.init(root: root)
    }

    /// The path a volume is mounted at, ending in a backslash.
    private static func root(ofItemAtPath path: String) -> String? {
        let capacity = 32_768
        return withUnsafeTemporaryAllocation(of: WCHAR.self, capacity: capacity) { buffer in
            let found = _wsuWin32Path(path).replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) {
                GetVolumePathNameW($0, buffer.baseAddress, DWORD(capacity))
            }
            return found ? String(decodingCString: buffer.baseAddress!, as: UTF16.self) : nil
        }
    }

    private init?(root: String) {
        var serial: DWORD = 0
        let capacity = Int(MAX_PATH) + 1
        let label: String? = withUnsafeTemporaryAllocation(of: WCHAR.self, capacity: capacity) { buffer in
            let found = root.withCString(encodedAs: UTF16.self) {
                GetVolumeInformationW($0, buffer.baseAddress, DWORD(capacity), &serial, nil, nil, nil, 0)
            }
            return found ? String(decodingCString: buffer.baseAddress!, as: UTF16.self) : nil
        }
        guard let label else { return nil }
        url = URL(fileURLWithPath: root, isDirectory: true)
        name = label.isEmpty ? String(root.dropLast()).components(separatedBy: "\\").last : label
        isLocal = root.withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) } != UINT(DRIVE_REMOTE)
        uuid = isLocal ? Self.identity(of: root, short: serial) : nil
    }

    /// A UUID made of the volume's serial number (of version 8, which holds
    /// what its maker likes). NTFS has one of 64 bits; other file systems
    /// have the 32 that `short` is.
    private static func identity(of root: String, short: DWORD) -> String {
        var number = UInt64(short)
        let folder = root.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        }
        if let folder, folder != INVALID_HANDLE_VALUE {
            var info = FILE_ID_INFO()
            if GetFileInformationByHandleEx(folder, FileIdInfo, &info, DWORD(MemoryLayout<FILE_ID_INFO>.size)) {
                number = info.VolumeSerialNumber
            }
            CloseHandle(folder)
        }
        func digits(_ value: UInt64, _ count: Int) -> String {
            let text = String(value, radix: 16, uppercase: true)
            return String(repeating: "0", count: count - text.count) + text
        }
        return [
            digits(number >> 32, 8), digits(number >> 16 & 0xFFFF, 4), "8" + digits(number >> 4 & 0xFFF, 3),
            "8" + digits(number & 0xF, 1) + "00", "000000000000",
        ].joined(separator: "-")
    }

    /// Runs something that may look into a drive with nothing in it, without
    /// Windows asking the user for a disk.
    static func withoutAsking<Result>(_ body: () throws -> Result) rethrows -> Result {
        var mode: DWORD = 0
        SetThreadErrorMode(DWORD(SEM_FAILCRITICALERRORS), &mode)
        defer { SetThreadErrorMode(mode, nil) }
        return try body()
    }
}

extension URLResourceValues {
    /// Not Apple API. The standard overlay pins `volume` to this.
    public var _wsuVolume: URL? { _wsuFacts.map { $0.volume?.url } ?? volume }
    /// Not Apple API. The standard overlay pins `volumeName` to this.
    public var _wsuVolumeName: String? { _wsuFacts.map { $0.volume?.name } ?? volumeName }
    /// Not Apple API. The standard overlay pins `volumeLocalizedName` to this.
    public var _wsuVolumeLocalizedName: String? { _wsuFacts.map { $0.volume?.name } ?? volumeLocalizedName }
    /// Not Apple API. The standard overlay pins `volumeUUIDString` to this.
    public var _wsuVolumeUUIDString: String? { _wsuFacts.map { $0.volume?.uuid } ?? volumeUUIDString }
    /// Not Apple API. The standard overlay pins `volumeIsLocal` to this.
    public var _wsuVolumeIsLocal: Bool? { _wsuFacts.map { $0.volume?.isLocal } ?? volumeIsLocal }
}
