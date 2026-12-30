import Foundation

@main
struct AudioRangesTests {
    private static func testResponseValidation() {
        let block = AudioRanges.block
        let maximum = AudioRanges.maximumSize
        func validate(
            _ header: String?, _ length: Int64, start: Int = 0, limit: Int = AudioRanges.block, status: Int = 206
        ) -> Int? {
            AudioRangeResponse.validate(
                statusCode: status, contentLength: length, contentRange: header,
                expectedStart: start, maxBytes: limit
            )
        }

        let first = "bytes 0-\(block - 1)/\(block * 2)"
        precondition(validate("bytes 0-0/1", 1) == 1)
        precondition(validate(first, Int64(block)) == block * 2)
        precondition(validate("bytes \(block)-\(block * 2 - 1)/\(maximum)", Int64(block), start: block) == maximum)
        precondition(validate("bytes \(block)-\(block + 6)/\(block + 7)", 7, start: block, limit: 7) == block + 7)
        let last = maximum - maximum % block
        precondition(validate("bytes \(last)-\(maximum - 1)/\(maximum)", Int64(maximum - last), start: last) == maximum)

        for status in [200, 204, 301, 404, 416, 500] {
            precondition(validate(first, Int64(block), status: status) == nil)
        }
        for length in [Int64.min, -1, 0, 1, Int64(block - 1), Int64(block + 1), Int64.max] {
            precondition(validate(first, length) == nil)
        }
        for header in [nil, "", "bytes", "bytes */3", "bytes 0-2/*", "bytes 0-2/0", "bytes 0-2/-3",
                       "bytes 0-2/2", "bytes 0-2/4", "bytes 0-2/03", "bytes 0-2/3/3", "bytes 0-2/3 ",
                       "bytes 0-2/999999999999999999999", "bytes 0-2/3,bytes 0-2/3", "items 0-2/3",
                       "bytes 0-3/3", "bytes 0-1/3", "bytes 1-2/3", "bytes 2-0/3"] {
            precondition(validate(header, 3) == nil)
        }
        precondition(validate("bytes 0-\(block)/\(block + 1)", Int64(block + 1), limit: block + 1) == nil)
        precondition(validate("bytes 0-\(block - 1)/\(maximum + 1)", Int64(block)) == nil)
        precondition(validate(first, Int64(block), start: block) == nil)
        precondition(validate(first, Int64(block), limit: block - 1) == nil)
        precondition(validate("bytes 1-2/3", 2, start: 1) == nil)
        for start in [Int.min, -block, -1, maximum, Int.max] {
            precondition(validate(first, Int64(block), start: start) == nil)
        }
    }

    static func main() throws {
        testResponseValidation()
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
