import Foundation

extension Array where Element: Sendable {
    /// Order-preserving `map` that runs on all cores. Meant for file system work, where the wait dominates.
    func concurrentMap<Result: Sendable>(_ transform: @Sendable (Element) -> Result) -> [Result] {
        guard count > 1 else { return map(transform) }
        let slots = Slots<Result>(count: count)
        withoutActuallyEscaping(transform) { work in
            DispatchQueue.concurrentPerform(iterations: count) { index in
                slots.set(work(self[index]), at: index)
            }
        }
        return slots.values
    }
}

private final class Slots<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value?]

    init(count: Int) { storage = Array(repeating: nil, count: count) }

    func set(_ value: Value, at index: Int) {
        lock.lock()
        storage[index] = value
        lock.unlock()
    }

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return storage.compactMap { $0 }
    }
}
