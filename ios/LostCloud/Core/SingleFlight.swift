import Foundation

/// Thread-safe lock-guarded LRU memory cache supporting entry-count and/or byte-cost budgets.
/// Trims inside the same lock acquisition to avoid double-locking on inserts.
final class MemoryLRU<Key: Hashable, Value>: @unchecked Sendable {
    private struct Entry {
        var value: Value
        var cost: Int
        var stamp: UInt64
    }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var totalCost = 0
    private var tick: UInt64 = 0
    private let maxEntries: Int?
    private let maxCost: Int?

    init(maxEntries: Int? = nil, maxCost: Int? = nil) {
        self.maxEntries = maxEntries
        self.maxCost = maxCost
    }

    func get(_ key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[key] else { return nil }
        tick &+= 1
        entry.stamp = tick
        entries[key] = entry
        return entry.value
    }

    func set(_ value: Value, for key: Key, cost: Int = 1) {
        let clampedCost = max(0, cost)
        lock.lock()
        defer { lock.unlock() }
        tick &+= 1
        if let previous = entries[key] {
            totalCost -= previous.cost
        }
        entries[key] = Entry(value: value, cost: clampedCost, stamp: tick)
        totalCost += clampedCost
        trimLocked(targetCost: maxCost, targetCount: maxEntries)
    }

    func trim(toCost limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        trimLocked(targetCost: max(0, limit), targetCount: maxEntries)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        totalCost = 0
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    private func trimLocked(targetCost: Int?, targetCount: Int?) {
        let overCost = targetCost.map { totalCost > $0 } ?? false
        let overCount = targetCount.map { entries.count > $0 } ?? false
        guard overCost || overCount else { return }

        let costFloor = targetCost.map { $0 * 9 / 10 }
        let countFloor = targetCount.map { max(1, $0 - ($0 / 10)) }

        for (key, entry) in entries.sorted(by: { $0.value.stamp < $1.value.stamp }) {
            let stillOverCost = costFloor.map { totalCost > $0 } ?? false
            let stillOverCount = countFloor.map { entries.count > $0 } ?? false
            guard stillOverCost || stillOverCount else { break }
            entries.removeValue(forKey: key)
            totalCost -= entry.cost
        }
    }
}

/// Deduplicates concurrent async work by key.
/// A shared task is only cancelled when every waiting caller has cancelled;
/// if the task already completed before cancellation arrived, `onComplete` still runs.
actor SingleFlight<Key: Hashable & Sendable, Value: Sendable> {
    private struct Flight {
        let task: Task<Value?, Never>
        var waiters: Set<UUID>
        var completed: Bool = false
    }

    private var flights: [Key: Flight] = [:]

    func run(
        for key: Key,
        priority: TaskPriority = .userInitiated,
        onComplete: (@Sendable (Key, Value) -> Void)? = nil,
        work: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let waiter = UUID()
        let task: Task<Value?, Never>

        if var existing = flights[key] {
            existing.waiters.insert(waiter)
            flights[key] = existing
            task = existing.task
        } else {
            task = Task.detached(priority: priority) {
                let value = await work()
                if let value {
                    onComplete?(key, value)
                }
                return value
            }
            flights[key] = Flight(task: task, waiters: [waiter])
        }

        return await withTaskCancellationHandler {
            let result = await task.value
            let cancelled = Task.isCancelled
            self.finish(key: key, waiter: waiter, completed: true, cancelled: cancelled)
            return cancelled ? nil : result
        } onCancel: {
            Task { await self.finish(key: key, waiter: waiter, completed: false, cancelled: true) }
        }
    }

    private func finish(key: Key, waiter: UUID, completed: Bool, cancelled: Bool) {
        guard var flight = flights[key], flight.waiters.remove(waiter) != nil else { return }
        if completed { flight.completed = true }
        if flight.waiters.isEmpty {
            if cancelled && !flight.completed {
                flight.task.cancel()
            }
            flights.removeValue(forKey: key)
        } else {
            flights[key] = flight
        }
    }
}
