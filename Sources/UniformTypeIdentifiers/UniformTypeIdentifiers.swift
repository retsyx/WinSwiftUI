// WSUUniformTypeIdentifiers: stands in for Apple's UniformTypeIdentifiers.
//
// macOS keeps the type hierarchy in a system database fed by every installed
// app. Here it is a table of the system-declared types (Declarations.swift)
// plus whatever the running app declares in its Info.plist or creates with
// `UTType(exportedAs:)`.
// Owner: work package 1.5A. This file is the cross-module spine; expand freely.

import Foundation

/// A kind of tag that names a type outside the identifier system, such as a
/// filename extension.
public struct UTTagClass: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The tag is a filename extension, without the dot.
    public static let filenameExtension = UTTagClass(rawValue: "public.filename-extension")
    /// The tag is a MIME type.
    public static let mimeType = UTTagClass(rawValue: "public.mime-type")

    public var description: String { rawValue }
}

/// A type of file or data, named by a uniform type identifier.
public struct UTType: Sendable {
    /// The type's identifier, such as `public.png`.
    public let identifier: String

    fileprivate init(known identifier: String) {
        self.identifier = identifier
    }

    /// The type with the given identifier, or nil if nothing declares it.
    public init?(_ identifier: String) {
        guard let record = TypeRegistry.shared.record(for: identifier) else { return nil }
        self.identifier = record.identifier
    }

    /// The type a filename extension stands for, among those conforming to
    /// `supertype`. An extension nothing declares gets a dynamic type.
    public init?(filenameExtension: String, conformingTo supertype: UTType = .data) {
        self.init(tag: filenameExtension, tagClass: .filenameExtension, conformingTo: supertype)
    }

    /// The type a MIME type stands for, among those conforming to `supertype`.
    public init?(mimeType: String, conformingTo supertype: UTType = .data) {
        self.init(tag: mimeType, tagClass: .mimeType, conformingTo: supertype)
    }

    /// The preferred type for a tag, among those conforming to `supertype`.
    /// A tag nothing declares gets a dynamic type that carries it.
    public init?(tag: String, tagClass: UTTagClass, conformingTo supertype: UTType?) {
        guard !tag.isEmpty else { return nil }
        if let declared = UTType.types(tag: tag, tagClass: tagClass, conformingTo: supertype).first(where: { !$0.isDynamic }) {
            self = declared
        } else {
            identifier = TypeRegistry.dynamicIdentifier(tag: tag, tagClass: tagClass, supertype: supertype?.identifier)
        }
    }

    /// A type this app owns and declares in its Info.plist. If the declaration
    /// is missing, the type exists for this process and conforms to `parentType`.
    public init(exportedAs identifier: String, conformingTo parentType: UTType? = nil) {
        self.identifier = TypeRegistry.shared.declare(identifier, conformingTo: parentType?.identifier)
    }

    /// A type another app owns, which this app declares in its Info.plist so
    /// that it is known when the owner is not installed.
    public init(importedAs identifier: String, conformingTo parentType: UTType? = nil) {
        self.identifier = TypeRegistry.shared.declare(identifier, conformingTo: parentType?.identifier)
    }

    /// Every type that carries the tag and conforms to `supertype`, preferred
    /// type first. The list ends with a dynamic type when nothing declares the tag.
    public static func types(tag: String, tagClass: UTTagClass, conformingTo supertype: UTType?) -> [UTType] {
        let declared = TypeRegistry.shared.identifiers(tag: tag, tagClass: tagClass)
            .map(UTType.init(known:))
            .filter { type in supertype.map(type.conforms(to:)) ?? true }
        if !declared.isEmpty || tag.isEmpty { return declared }
        return [UTType(known: TypeRegistry.dynamicIdentifier(tag: tag, tagClass: tagClass, supertype: supertype?.identifier))]
    }

    private var record: TypeRecord? { TypeRegistry.shared.record(for: identifier) }

    /// The tags of each class that name this type, preferred tag first.
    public var tags: [UTTagClass: [String]] {
        guard let record else { return [:] }
        var result: [UTTagClass: [String]] = [:]
        if !record.extensions.isEmpty { result[.filenameExtension] = record.extensions }
        if !record.mimeTypes.isEmpty { result[.mimeType] = record.mimeTypes }
        return result
    }

    /// The filename extension to give a file of this type, without the dot.
    public var preferredFilenameExtension: String? { record?.extensions.first }

    /// The MIME type to use for data of this type.
    public var preferredMIMEType: String? { record?.mimeTypes.first }

    /// A description of the type for people.
    public var localizedDescription: String? { record?.description }

    /// The version of the type's declaration, if it has one.
    public var version: Int? { nil }

    /// A page documenting the type, if its declaration names one.
    public var referenceURL: URL? { nil }

    /// Whether the type was made up to carry a tag that nothing declares.
    public var isDynamic: Bool { identifier.hasPrefix(TypeRegistry.dynamicPrefix) }

    /// Whether the system or an app declares the type.
    public var isDeclared: Bool { !isDynamic && record != nil }

    /// Whether the type's identifier is in the `public` domain.
    public var isPublic: Bool { identifier.lowercased().hasPrefix("public.") }

    /// Every type this one conforms to, directly or through another type.
    public var supertypes: Set<UTType> {
        var found: Set<UTType> = []
        var pending = record?.supertypes ?? []
        while let next = pending.popLast() {
            let type = UTType(known: next)
            guard found.insert(type).inserted else { continue }
            pending.append(contentsOf: TypeRegistry.shared.record(for: next)?.supertypes ?? [])
        }
        return found
    }

    /// Whether this type is `type` or a more specific kind of it.
    public func conforms(to type: UTType) -> Bool {
        self == type || supertypes.contains(type)
    }

    /// Whether `type` is a more specific kind of this type.
    public func isSupertype(of type: UTType) -> Bool {
        self != type && type.conforms(to: self)
    }

    /// Whether this type is a more specific kind of `type`.
    public func isSubtype(of type: UTType) -> Bool {
        self != type && conforms(to: type)
    }
}

extension UTType: Hashable {
    // Identifiers compare without regard to case.
    public static func == (lhs: UTType, rhs: UTType) -> Bool {
        lhs.identifier == rhs.identifier || lhs.identifier.lowercased() == rhs.identifier.lowercased()
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(identifier.lowercased())
    }
}

extension UTType: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let identifier = try container.decode(String.self)
        guard let type = UTType(identifier) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown type identifier \(identifier)")
        }
        self = type
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(identifier)
    }
}

extension UTType: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { identifier }

    public var debugDescription: String {
        let details = [localizedDescription, isDynamic ? "dynamic" : nil].compactMap { $0 }
        return details.isEmpty ? identifier : "\(identifier) (\(details.joined(separator: ", ")))"
    }
}

// MARK: The registry

/// What is known about one type.
struct TypeRecord {
    var identifier: String
    var supertypes: [String]
    var extensions: [String] = []
    var mimeTypes: [String] = []
    var description: String?
}

/// The process-wide table of types: the system's, the app's, and those made at run time.
final class TypeRegistry: @unchecked Sendable {
    static let shared = TypeRegistry()
    static let dynamicPrefix = "dyn.a"

    private let lock = NSLock()
    private var records: [String: TypeRecord] = [:]
    /// Identifiers in declaration order, so that the first declaration of a tag is preferred.
    private var order: [String] = []

    private init() {
        for record in systemDeclarations { insert(record) }
        loadDeclarations(from: Bundle.main.infoDictionary ?? [:])
    }

    private func insert(_ record: TypeRecord) {
        let key = record.identifier.lowercased()
        if records.updateValue(record, forKey: key) == nil { order.append(key) }
    }

    func record(for identifier: String) -> TypeRecord? {
        if identifier.hasPrefix(Self.dynamicPrefix) { return Self.dynamicRecord(identifier) }
        return lock.withLock { records[identifier.lowercased()] }
    }

    /// The declared types that carry a tag, in declaration order.
    func identifiers(tag: String, tagClass: UTTagClass) -> [String] {
        let wanted = tag.lowercased()
        return lock.withLock {
            order.compactMap { key -> String? in
                guard let record = records[key] else { return nil }
                let tags = tagClass == .filenameExtension ? record.extensions
                    : tagClass == .mimeType ? record.mimeTypes : []
                return tags.contains(wanted) ? record.identifier : nil
            }
        }
    }

    /// The canonical identifier for a type an app says it declares, adding a
    /// bare record when no declaration was found.
    func declare(_ identifier: String, conformingTo parent: String?) -> String {
        lock.withLock {
            if let existing = records[identifier.lowercased()] { return existing.identifier }
            insert(TypeRecord(identifier: identifier, supertypes: parent.map { [$0] } ?? []))
            return identifier
        }
    }

    /// Reads `UTExportedTypeDeclarations` and `UTImportedTypeDeclarations`.
    /// An exported declaration wins over an imported one of the same type.
    func loadDeclarations(from info: [String: Any]) {
        func strings(_ value: Any?) -> [String] {
            if let one = value as? String { return [one] }
            return value as? [String] ?? []
        }
        for (key, replaces) in [("UTImportedTypeDeclarations", false), ("UTExportedTypeDeclarations", true)] {
            for declaration in info[key] as? [[String: Any]] ?? [] {
                guard let identifier = declaration["UTTypeIdentifier"] as? String, !identifier.isEmpty else { continue }
                let tags = declaration["UTTypeTagSpecification"] as? [String: Any] ?? [:]
                let record = TypeRecord(
                    identifier: identifier,
                    supertypes: strings(declaration["UTTypeConformsTo"]),
                    extensions: strings(tags[UTTagClass.filenameExtension.rawValue]).map { $0.lowercased() },
                    mimeTypes: strings(tags[UTTagClass.mimeType.rawValue]).map { $0.lowercased() },
                    description: declaration["UTTypeDescription"] as? String)
                lock.withLock {
                    if replaces || records[identifier.lowercased()] == nil { insert(record) }
                }
            }
        }
    }

    // A dynamic identifier carries its tag and supertype in its own text:
    // "dyn.a" followed by the hexadecimal UTF-8 of "<tag class>|<tag>|<supertype>".
    // Apple's dynamic identifiers use an encoding of their own, which is not
    // documented; only the `dyn.` prefix is shared.

    static func dynamicIdentifier(tag: String, tagClass: UTTagClass, supertype: String?) -> String {
        let payload = "\(tagClass.rawValue)|\(tag.lowercased())|\(supertype ?? "")"
        let digits = Array("0123456789abcdef")
        return dynamicPrefix + String(payload.utf8.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0xF)]] })
    }

    private static func dynamicRecord(_ identifier: String) -> TypeRecord? {
        let digits = Array(identifier.dropFirst(dynamicPrefix.count).utf8)
        guard digits.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Character(UnicodeScalar(digits[index])).hexDigitValue,
                  let low = Character(UnicodeScalar(digits[index + 1])).hexDigitValue else { return nil }
            bytes.append(UInt8(high << 4 | low))
        }
        let parts = String(decoding: bytes, as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[1].isEmpty else { return nil }
        var record = TypeRecord(identifier: identifier, supertypes: parts[2].isEmpty ? [] : [parts[2]])
        switch UTTagClass(rawValue: parts[0]) {
        case .filenameExtension: record.extensions = [parts[1]]
        case .mimeType: record.mimeTypes = [parts[1]]
        default: break
        }
        return record
    }
}
