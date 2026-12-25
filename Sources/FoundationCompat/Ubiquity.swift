// iCloud. There is none on Windows, so no item is in it, and these answer as
// they do on a Mac for a user without iCloud and for files outside it. A
// folder another service keeps in the cloud is an ordinary folder here, as it
// is on a Mac.

/// How much of an item in iCloud is on this computer.
public struct URLUbiquitousItemDownloadingStatus: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The item has to be downloaded before it can be read.
    public static let notDownloaded = Self(rawValue: "NSURLUbiquitousItemDownloadingStatusNotDownloaded")
    /// A version of the item is here, and there is a newer one.
    public static let downloaded = Self(rawValue: "NSURLUbiquitousItemDownloadingStatusDownloaded")
    /// The newest version of the item is here.
    public static let current = Self(rawValue: "NSURLUbiquitousItemDownloadingStatusCurrent")
}

extension URLResourceValues {
    /// Nil, as for any item that is not in iCloud.
    public var ubiquitousItemDownloadingStatus: URLUbiquitousItemDownloadingStatus? { nil }

    /// Not Apple API. The standard overlay pins `isUbiquitousItem` to this.
    public var _wsuIsUbiquitousItem: Bool? { _wsuFacts.map(\.isUbiquitous) ?? isUbiquitousItem }
}

extension FileManager {
    /// The user's identity in iCloud. Nil, as for a user who has none.
    public var ubiquityIdentityToken: (any NSCoding & NSCopying & NSObjectProtocol)? { nil }

    /// Whether an item is in iCloud.
    public func isUbiquitousItem(at url: URL) -> Bool { false }

    /// The app's folder in iCloud. Nil, as for a user without iCloud.
    public func url(forUbiquityContainerIdentifier containerIdentifier: String?) -> URL? { nil }

    /// Asks for an item to be downloaded from iCloud, which fails for one
    /// that is not there.
    public func startDownloadingUbiquitousItem(at url: URL) throws {
        let isThere = _wsuFileExists(atPath: _wsuFileSystemURL(url).path)
        throw CocoaError(isThere ? .ubiquitousFileUnavailable : .fileNoSuchFile, userInfo: [NSURLErrorKey: url])
    }

    /// Asks for the local copy of an item in iCloud to be removed, which
    /// fails for one that is not there.
    public func evictUbiquitousItem(at url: URL) throws {
        try startDownloadingUbiquitousItem(at: url)
    }
}
