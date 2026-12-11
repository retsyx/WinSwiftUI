// WSUCoreServices: stands in for Apple's CoreServices umbrella.
//
// Launch Services' quarantine keys: the keys of the dictionary that
// `URLResourceValues.quarantineProperties` reads and writes. Each value is
// the constant's name without its leading `k`, as Apple's are.

@_exported import Foundation
@_exported import WSUCoreFoundation

/// The name of the app that received the file.
public let kLSQuarantineAgentNameKey: CFString = "LSQuarantineAgentName"
/// The bundle identifier of the app that received the file.
public let kLSQuarantineAgentBundleIdentifierKey: CFString = "LSQuarantineAgentBundleIdentifier"
/// When the file was received, a date.
public let kLSQuarantineTimeStampKey: CFString = "LSQuarantineTimeStamp"
/// How the file was received: one of the `kLSQuarantineType` values.
public let kLSQuarantineTypeKey: CFString = "LSQuarantineType"
/// The URL of the resource the file was downloaded from.
public let kLSQuarantineDataURLKey: CFString = "LSQuarantineDataURL"
/// The URL of the page or message the file came from.
public let kLSQuarantineOriginURLKey: CFString = "LSQuarantineOriginURL"

public let kLSQuarantineTypeWebDownload: CFString = "LSQuarantineTypeWebDownload"
public let kLSQuarantineTypeOtherDownload: CFString = "LSQuarantineTypeOtherDownload"
public let kLSQuarantineTypeEmailAttachment: CFString = "LSQuarantineTypeEmailAttachment"
public let kLSQuarantineTypeInstantMessageAttachment: CFString = "LSQuarantineTypeInstantMessageAttachment"
public let kLSQuarantineTypeCalendarEventAttachment: CFString = "LSQuarantineTypeCalendarEventAttachment"
public let kLSQuarantineTypeOtherAttachment: CFString = "LSQuarantineTypeOtherAttachment"
