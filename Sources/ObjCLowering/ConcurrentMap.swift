import Dispatch

/// `transform` applied to each of `elements`, on as many threads as the
/// machine runs at once, with the results in the elements' order. The
/// elements are taken largest `cost` first, so that a large one does not
/// start last and keep every other thread waiting.
func concurrentMap<Element, Result>(_ elements: [Element], cost: (Element) -> Int,
                                    _ transform: (Element) -> Result) -> [Result] {
    let order = elements.indices.sorted { cost(elements[$0]) > cost(elements[$1]) }
    var results = [Result?](repeating: nil, count: elements.count)
    results.withUnsafeMutableBufferPointer { buffer in
        // Each iteration writes its own element's slot only.
        let slots = buffer
        DispatchQueue.concurrentPerform(iterations: order.count) { position in
            let index = order[position]
            slots[index] = transform(elements[index])
        }
    }
    return results.map { $0! }
}
