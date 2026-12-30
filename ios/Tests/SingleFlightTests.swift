import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private final class SyncCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _count += 1
        return _count
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }
}

private func testMemoryLRUEvictionAndRecency() {
    let cache = MemoryLRU<String, Int>(maxEntries: 3, maxCost: 10)
    cache.set(1, for: "a", cost: 4)
    cache.set(2, for: "b", cost: 4)
    // Touch "a" so "b" becomes least recently used.
    check(cache.get("a") == 1, "Hit promotes 'a'")
    cache.set(3, for: "c", cost: 4) // total 12 > 10 -> trims to floor 9 -> evicts "b"
    check(cache.get("b") == nil, "Least recently used 'b' evicted by cost")
    check(cache.get("a") == 1 && cache.get("c") == 3, "'a' and 'c' retained")
    check(cache.count == 2, "Count consistent after cost eviction")

    // Count cap eviction
    let countCache = MemoryLRU<String, String>(maxEntries: 2, maxCost: 1000)
    countCache.set("v1", for: "k1", cost: 1)
    countCache.set("v2", for: "k2", cost: 1)
    _ = countCache.get("k1") // promote k1
    countCache.set("v3", for: "k3", cost: 1) // exceeds maxEntries=2 -> evicts k2
    check(countCache.get("k2") == nil, "Count eviction removes LRU k2")
    check(countCache.get("k1") == "v1" && countCache.get("k3") == "v3", "k1 & k3 remain")

    // Overwriting existing key + trim(toCost:) + removeAll
    countCache.set("v3-big", for: "k3", cost: 50)
    check(countCache.count == 2, "Overwrite preserves entry count")
    countCache.trim(toCost: 10)
    check(countCache.count <= 1, "trim enforces target cost")
    countCache.removeAll()
    check(countCache.count == 0, "removeAll empties cache")
}

private func testSingleFlightDeduplication() async {
    let flight = SingleFlight<String, Int>()
    let executions = SyncCounter()
    let completed = SyncCounter()

    async let r1 = flight.run(
        for: "key1",
        onComplete: { _, _ in completed.increment() }
    ) {
        executions.increment()
        try? await Task.sleep(nanoseconds: 50_000_000)
        return 42
    }

    async let r2 = flight.run(
        for: "key1",
        onComplete: { _, _ in completed.increment() }
    ) {
        executions.increment()
        try? await Task.sleep(nanoseconds: 50_000_000)
        return 99
    }

    let (v1, v2) = await (r1, r2)
    check(v1 == v2 && (v1 == 42 || v1 == 99), "Both callers receive identical shared result, got \(String(describing: v1)), \(String(describing: v2))")
    check(executions.count == 1, "Operation executes exactly once for concurrent callers")
    check(completed.count == 1, "onComplete runs exactly once")
}

private func testSingleFlightPartialCancellation() async {
    let flight = SingleFlight<String, String>()
    let executions = SyncCounter()

    let t1 = Task<String?, Never> {
        await flight.run(for: "shared") {
            executions.increment()
            try? await Task.sleep(nanoseconds: 80_000_000)
            return Task.isCancelled ? nil : "ok"
        }
    }
    let t2 = Task<String?, Never> {
        try? await Task.sleep(nanoseconds: 10_000_000)
        return await flight.run(for: "shared") {
            executions.increment()
            return "second"
        }
    }

    try? await Task.sleep(nanoseconds: 25_000_000)
    t1.cancel()
    let v1 = await t1.value
    let v2 = await t2.value
    check(v1 == nil, "Cancelled first caller gets nil")
    check(v2 == "ok", "Remaining second caller still receives 'ok', got \(String(describing: v2))")
    check(executions.count == 1, "Underlying work not re-run while second waiter is alive")
}

private func testSingleFlightAllWaitersCancelled() async {
    let flight = SingleFlight<String, String>()
    let cancelledFlag = SyncCounter()

    let t1 = Task<String?, Never> {
        await flight.run(for: "cancel-all") {
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                return "done"
            } catch {
                cancelledFlag.increment()
                return nil
            }
        }
    }
    try? await Task.sleep(nanoseconds: 20_000_000)
    t1.cancel()
    let v1 = await t1.value
    try? await Task.sleep(nanoseconds: 30_000_000)
    check(v1 == nil, "Cancelled sole waiter returns nil")
    check(cancelledFlag.count == 1, "Underlying task is cancelled when all waiters cancel")
}

@main
struct SingleFlightTestsMain {
    static func main() async {
        testMemoryLRUEvictionAndRecency()
        await testSingleFlightDeduplication()
        await testSingleFlightPartialCancellation()
        await testSingleFlightAllWaitersCancelled()
        print("SingleFlightTests OK")
    }
}
