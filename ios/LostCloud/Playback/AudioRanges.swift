import Foundation

enum AudioRangeResponse {
    /// Returns the resource size only for a complete block or its exact EOF tail.
    static func validate(
        statusCode: Int,
        contentLength: Int64,
        contentRange: String?,
        expectedStart: Int,
        maxBytes: Int
    ) -> Int? {
        guard statusCode == 206, (1...Int64(AudioRanges.block)).contains(contentLength),
              contentLength <= Int64(maxBytes), expectedStart >= 0,
              expectedStart % AudioRanges.block == 0,
              let contentRange, let slash = contentRange.lastIndex(of: "/"),
              let total = Int(contentRange[contentRange.index(after: slash)...]),
              total <= AudioRanges.maximumSize, expectedStart < total,
              Int(contentLength) == min(AudioRanges.block, total - expectedStart),
              contentRange == "bytes \(expectedStart)-\(expectedStart + Int(contentLength) - 1)/\(total)"
        else { return nil }
        return total
    }
}

/// Tracks complete 512 KB ranges using an inline 64-bit bitset (zero heap
/// allocations up to 32 MB, overflowing to `[UInt64]` only for longer mixes).
struct AudioRanges {
    static let block = 512 * 1024
    static let maximumSize = Int(Int32.max)
    private(set) var size = 0
    private var lowBits: UInt64 = 0
    private var extraBits: [UInt64] = []
    private var next = 0

    var complete: Bool { size > 0 && next &* Self.block >= size }

    @inline(__always)
    private func has(_ index: Int) -> Bool {
        if index < 64 { return (lowBits & (1 &<< UInt64(index))) != 0 }
        let word = (index &- 64) &>> 6
        guard word < extraBits.count else { return false }
        return (extraBits[word] & (1 &<< UInt64(index & 63))) != 0
    }

    @inline(__always)
    private mutating func insert(_ index: Int) {
        if index < 64 {
            lowBits |= (1 &<< UInt64(index))
        } else {
            let word = (index &- 64) &>> 6
            if word >= extraBits.count {
                extraBits.append(contentsOf: repeatElement(0, count: word - extraBits.count + 1))
            }
            extraBits[word] |= (1 &<< UInt64(index & 63))
        }
    }

    func request(prioritizing offsets: [Int]) -> Range<Int>? {
        if complete { return nil }
        if size == 0 { return 0..<Self.block }
        var chosen = next
        for offset in offsets where offset >= 0 && offset < size {
            let index = offset / Self.block
            if !has(index) {
                chosen = index
                break
            }
        }
        let start = chosen &* Self.block
        return start..<min(size, start &+ Self.block)
    }

    mutating func record(_ range: Range<Int>, total: Int) throws {
        guard total > 0, total <= Self.maximumSize, size == 0 || size == total,
              range.lowerBound >= 0, range.lowerBound < total, range.lowerBound % Self.block == 0,
              range.upperBound == min(total, range.lowerBound + Self.block),
              !range.isEmpty else { throw URLError(.badServerResponse) }
        size = total
        insert(range.lowerBound / Self.block)
        if next < 64 {
            let missing = (~lowBits) &>> UInt64(next)
            if missing != 0 {
                next &+= missing.trailingZeroBitCount
                return
            }
            next = 64
        }
        while has(next) { next &+= 1 }
    }

    @inline(__always)
    func available(at offset: Int) -> Int {
        guard offset >= 0, offset < size, has(offset / Self.block) else { return 0 }
        return min(size &- offset, Self.block &- offset % Self.block)
    }
}
