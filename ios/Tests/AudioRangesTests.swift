import Foundation

@main
struct AudioRangesTests {
    static func main() throws {
        let block = AudioRanges.block
        for size in [1, block - 1, block, block + 1, 20 * block + 67, 64 * block, 130 * block + 1, AudioRanges.maximumSize] {
            var ranges = AudioRanges()
            var total = 0
            while let next = ranges.request(prioritizing: [-1, size, size - 1]) {
                let received = next.lowerBound..<min(next.upperBound, size)
                if total == block { precondition(received.contains(size - 1)) }
                precondition(ranges.available(at: received.lowerBound) == 0)
                try ranges.record(received, total: size)
                precondition(ranges.available(at: received.lowerBound) == received.count)
                precondition(ranges.available(at: received.upperBound - 1) == 1)
                total += received.count
            }
            precondition(total == size && ranges.complete)
        }
        var invalid = AudioRanges()
        try invalid.record(0..<block, total: block + 10)
        for (range, size) in [(0..<1, block + 10), (block..<(block+9), block+9),
                              (block..<(block+9), block+10), (1..<block, block+10)] {
            do {
                try invalid.record(range, total: size)
                fatalError("accepted corrupt range")
            } catch is URLError {}
        }
        precondition(!invalid.complete)
        var empty = AudioRanges()
        for (range, size) in [(0..<block, Int.max), ((Int.max - block + 1)..<Int.max, block)] {
            do {
                try empty.record(range, total: size)
                fatalError("accepted out-of-range length or offset")
            } catch is URLError {}
        }
        precondition(empty.size == 0)
        print("Range tests passed")
    }
}
