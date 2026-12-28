import Foundation

public struct ProxyCounters: Equatable {
    public var totalRequests: Int = 0
    public var intercepted: Int = 0
    public var tunneled: Int = 0
    public var blocked: Int = 0
    public var failed: Int = 0
    public var bytesOut: Int = 0
    public var bytesIn: Int = 0

    public init() {}
}

public final class ProxyStats {
    public static let shared = ProxyStats()

    private let lock = NSLock()
    private var counters = ProxyCounters()

    private init() {}

    public func increment(_ keyPath: WritableKeyPath<ProxyCounters, Int>, by value: Int = 1) {
        guard value != 0 else { return }
        lock.lock()
        counters[keyPath: keyPath] += value
        lock.unlock()
    }

    public func snapshot() -> ProxyCounters {
        lock.lock()
        defer { lock.unlock() }
        return counters
    }

    public func reset() {
        lock.lock()
        counters = ProxyCounters()
        lock.unlock()
    }
}
