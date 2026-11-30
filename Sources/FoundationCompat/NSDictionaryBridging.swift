// Initializers that Mac source reaches through implicit bridging.
//
// On macOS an `NSDictionary` converts to `[AnyHashable: Any]` without a cast
// wherever one is expected, because the two are bridged by the Objective-C
// runtime. Without that runtime the conversion needs an explicit cast, so a
// call such as `NSMutableDictionary(dictionary: someNSDictionary)` finds no
// initializer. The forms that target apps use are declared here, one by one;
// the conversion itself cannot be supplied in general.

extension NSDictionary {
    /// A dictionary with the keys and values of another.
    public convenience init(dictionary otherDictionary: NSDictionary) {
        var contents: [AnyHashable: Any] = [:]
        contents.reserveCapacity(otherDictionary.count)
        for (key, value) in otherDictionary {
            guard let key = key as? AnyHashable else { continue }
            contents[key] = value
        }
        self.init(dictionary: contents)
    }
}
