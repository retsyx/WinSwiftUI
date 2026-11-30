// WSUCoreFoundation: stands in for Apple's CoreFoundation module.
//
// Windows Foundation ships no CoreFoundation module. CF types here alias their
// Foundation counterparts, so that a bridging cast such as `data as CFData`
// reduces to `data as NSData`, which the toolchain supports.
// Owner: work package 1.5A. This file is the cross-module spine; expand freely.

@_exported import Foundation

public typealias CFTypeRef = AnyObject
public typealias CFTypeID = UInt
public typealias CFIndex = Int
public typealias CFTimeInterval = Double
public typealias CFString = NSString
public typealias CFData = NSData
public typealias CFDictionary = NSDictionary
public typealias CFArray = NSArray
public typealias CFURL = NSURL
public typealias CFNumber = NSNumber
