import Foundation

/// Tracks complete ranges only. The first request probes the size and format.
/// Later requests prioritize a seek over the sequential background fill.
struct AudioRanges {
    static let block = 512 * 1024
    private(set) var size = 0
    private(set) var received = Set<Int>()
    private var next = 0

    var complete: Bool { size > 0 && next * Self.block >= size }

    func request(prioritizing offsets: [Int]) -> Range<Int>? {
        if complete { return nil }
        if size == 0 { return 0..<Self.block }
        let index = offsets.lazy.filter { $0 >= 0 && $0 < size }.map { $0 / Self.block }
            .first { !received.contains($0) } ?? next
        let start = index * Self.block
        return start..<min(size, start + Self.block)
    }

    mutating func record(_ range: Range<Int>, total: Int) throws {
        guard total > 0, total <= Int(Int32.max), size == 0 || size == total,
              range.lowerBound >= 0, range.lowerBound % Self.block == 0,
              range.upperBound == min(total, range.lowerBound + Self.block),
              !range.isEmpty else { throw URLError(.badServerResponse) }
        size = total
        received.insert(range.lowerBound / Self.block)
        while received.contains(next) { next += 1 }
    }

    func available(at offset: Int) -> Int {
        guard offset >= 0, offset < size, received.contains(offset / Self.block) else { return 0 }
        return min(size - offset, Self.block - offset % Self.block)
    }
}
