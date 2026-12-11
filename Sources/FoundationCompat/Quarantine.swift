// Quarantine: a file marked as received from elsewhere.
// Docs/mac-file-semantics.md, "What a file is".
//
// A Mac app marks a file it received (`URLResourceValues.quarantineProperties`),
// and the system then checks the file before it is first opened. Windows'
// mark is the Mark of the Web: the file's `Zone.Identifier` stream, which
// names the security zone the file came from, and which the shell, SmartScreen
// and programs such as Office read before they trust a file. So setting the
// properties writes both marks, each an extended attribute of the file
// (a named stream, Docs/mac-file-semantics.md, "Extended attributes"):
//
// - `Zone.Identifier`: `[ZoneTransfer]`, `ZoneId=3` (the Internet zone), and
//   the URLs the properties name, as Windows' own downloads record them:
//   `HostUrl` for `kLSQuarantineDataURLKey`, `ReferrerUrl` for
//   `kLSQuarantineOriginURLKey`.
// - `com.apple.quarantine`: a Mac's own text, `flags;time;agent;identifier`,
//   the time in hexadecimal seconds since 1970, so that Mac code which looks
//   for the attribute finds it.
//
// Reading gives the properties back from the two: the agent's name and the
// time from the Mac's attribute, the URLs from Windows'. A file that Windows
// itself marked (a browser's download) has only the second, and reads as a
// download too. A Mac keeps the type and the agent's bundle identifier in a
// database of its own, not on the file; here a file marked with a URL reads
// as a web download and any other as another download.
//
// A volume without named streams (FAT, some network shares) keeps neither
// mark, and Windows' own downloads there carry none: marking a file on one
// succeeds and leaves nothing, so that a copy can still be written there.

/// The names of the two attributes.
private let macAttribute = "com.apple.quarantine"
private let zoneAttribute = "Zone.Identifier"

// Launch Services' keys, which WSUCoreServices declares for apps.
private let agentNameKey = "LSQuarantineAgentName"
private let timeStampKey = "LSQuarantineTimeStamp"
private let typeKey = "LSQuarantineType"
private let dataURLKey = "LSQuarantineDataURL"
private let originURLKey = "LSQuarantineOriginURL"
private let webDownload = "LSQuarantineTypeWebDownload"
private let otherDownload = "LSQuarantineTypeOtherDownload"

/// An attribute's value as text, or nil when the item has none of the name.
private func attribute(_ name: String, ofItemAtPath path: String) -> String? {
    let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
    guard size >= 0 else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    let read = bytes.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
    guard read >= 0 else { return nil }
    return String(decoding: bytes.prefix(read), as: UTF8.self)
}

/// What a `Zone.Identifier` stream says: the zone, and the URLs.
private func zoneTransfer(_ text: String) -> (zone: Int?, host: String?, referrer: String?) {
    var zone: Int?, host: String?, referrer: String?
    for line in text.split(whereSeparator: \.isNewline) {
        guard let equals = line.firstIndex(of: "=") else { continue }
        let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
        let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        switch key {
        case "zoneid": zone = Int(value)
        case "hosturl": host = value
        case "referrerurl": referrer = value
        default: break
        }
    }
    return (zone, host, referrer)
}

/// The quarantine properties of an item, or nil when nothing marks it as
/// received from elsewhere.
func _wsuQuarantineProperties(ofItemAtPath path: String) -> [String: Any]? {
    let mac = attribute(macAttribute, ofItemAtPath: path)
    let zone = attribute(zoneAttribute, ofItemAtPath: path).map(zoneTransfer)
    // Windows' zones 3 and 4 are the Internet and the restricted sites; a
    // file from the intranet or a trusted site is not held back.
    let fromElsewhere = (zone?.zone ?? 0) >= 3
    guard mac != nil || fromElsewhere else { return nil }

    var properties: [String: Any] = [:]
    if let mac {
        let fields = mac.split(separator: ";", omittingEmptySubsequences: false)
        if fields.count > 1, let seconds = UInt64(fields[1], radix: 16) {
            properties[timeStampKey] = Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        if fields.count > 2, !fields[2].isEmpty { properties[agentNameKey] = String(fields[2]) }
    }
    let host = zone?.host.flatMap(URL.init(string:)), referrer = zone?.referrer.flatMap(URL.init(string:))
    if let host { properties[dataURLKey] = host }
    if let referrer { properties[originURLKey] = referrer }
    properties[typeKey] = host != nil || referrer != nil ? webDownload : otherDownload
    return properties
}

/// Marks an item as received from elsewhere, with the properties given, or
/// with nil removes both marks.
func _wsuSetQuarantineProperties(_ properties: [String: Any]?, ofItemAtPath path: String) throws {
    func failure(_ number: Int32) -> CocoaError {
        let code: CocoaError.Code
        switch number {
        case WSUDarwin.ENOENT, WSUDarwin.ENOTDIR: code = .fileNoSuchFile
        case WSUDarwin.EACCES, WSUDarwin.EPERM: code = .fileWriteNoPermission
        case WSUDarwin.EROFS: code = .fileWriteVolumeReadOnly
        case WSUDarwin.ENOSPC: code = .fileWriteOutOfSpace
        default: code = .fileWriteUnknown
        }
        return CocoaError(code, userInfo: [
            NSFilePathErrorKey: path,
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(number)),
        ])
    }
    guard let properties else {
        for name in [macAttribute, zoneAttribute] where removexattr(path, name, XATTR_NOFOLLOW) != 0 {
            let reason = WSUDarwin.errno
            if reason != WSUDarwin.ENOATTR, reason != WSUDarwin.ENOTSUP { throw failure(reason) }
        }
        return
    }

    func text(_ value: Any?) -> String? {
        let text = (value as? URL)?.absoluteString ?? (value as? NSURL)?.absoluteString ?? value as? String
        // One line of the stream each.
        return text.flatMap { $0.contains(where: \.isNewline) || $0.isEmpty ? nil : $0 }
    }
    var zone = "[ZoneTransfer]\r\nZoneId=3\r\n"
    if let referrer = text(properties[originURLKey]) { zone += "ReferrerUrl=\(referrer)\r\n" }
    if let host = text(properties[dataURLKey]) { zone += "HostUrl=\(host)\r\n" }

    let time = (properties[timeStampKey] as? Date ?? Date()).timeIntervalSince1970
    // The agent's name is one field of the text.
    let agent = (properties[agentNameKey] as? String ?? ProcessInfo.processInfo.processName)
        .map { $0 == ";" || $0.isNewline ? "_" : $0 }
    let mac = "0081;\(String(UInt64(max(0, time)), radix: 16));\(String(agent));\(UUID().uuidString)"

    for (name, value) in [(zoneAttribute, zone), (macAttribute, mac)] {
        let bytes = Array(value.utf8)
        guard setxattr(path, name, bytes, bytes.count, 0, XATTR_NOFOLLOW) == 0 else {
            let reason = WSUDarwin.errno
            // The volume keeps no such marks.
            if reason == WSUDarwin.ENOTSUP { return }
            throw failure(reason)
        }
    }
}
