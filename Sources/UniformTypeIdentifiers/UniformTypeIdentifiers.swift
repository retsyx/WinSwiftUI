// WSUUniformTypeIdentifiers: stands in for Apple's UniformTypeIdentifiers.
// Owner: work package 1.5A. This file is the cross-module spine; expand freely.

import Foundation

/// A type of file or data, named by a uniform type identifier.
public struct UTType: Hashable, Sendable {
    public var identifier: String

    public init?(_ identifier: String) {
        self.identifier = identifier
    }
}
