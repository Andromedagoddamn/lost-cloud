import Foundation

/// High-speed native smart search & sorting engine.
/// Uses a flat-memory Pigeonhole Bigram-Bitset inverted index and 64-bit Myers
/// bit-parallel semi-global Levenshtein distance. Supports typos (threshold 0.34),
/// Cyrillic <-> Latin transliteration, keyboard layout flips (йцукен <-> qwerty),
/// multi-word AND queries, and exact-match boosts.
enum NativeSearch {
    private static let queue = DispatchQueue(label: "LostCloud.Search", qos: .userInitiated)
    private static let cache = IndexPool()

    static func filter(_ tracks: [Track], query: String) -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !tracks.isEmpty else { return tracks }
        return queue.sync {
            guard !Task.isCancelled else { return [] }
            let engine = cache.engine(for: tracks)
            return engine.search(tracks, query: trimmed)
        }
    }

    static func sort(_ tracks: [Track], by order: TrackSort, isFullCatalog: Bool = false) -> [Track] {
        guard tracks.count > 1 else { return tracks }
        return queue.sync {
            guard !Task.isCancelled else { return [] }
            return cache.sort(tracks, by: order, cacheable: isFullCatalog)
        }
    }
}

// MARK: - Compact Single-Byte Alphabet & LUTs

private enum SearchTables {
    static let alphabet = 69
    static let bigramSlots = 69 * 69 // 4,761 direct-indexed slots (zero hashing)

    // Map folded byte -> compact symbol 0..68 (0 = separator, 1..26 = a..z, 27..36 = 0..9, 37..68 = а..я)
    static let sym: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 256)
        for c in 97...122 { t[c] = UInt8(c - 96) }
        for c in 48...57  { t[c] = UInt8(27 + c - 48) }
        for c in 0x80...0x9F { t[c] = UInt8(37 + c - 0x80) }
        return t
    }()

    // 64-bit character-presence mask (lossless lower bound for edit distance)
    static let charBit: [UInt64] = {
        var t = [UInt64](repeating: 0, count: 256)
        for c in 97...122 { t[c] = 1 &<< UInt64(c - 97) }
        for c in 48...57  { t[c] = 1 &<< UInt64(26 + c - 48) }
        for idx in 0..<32 {
            let bucket: UInt64
            switch idx {
            case 9: bucket = 8
            case 26, 28: bucket = 27
            case 29: bucket = 5
            default:
                bucket = UInt64(idx < 9 ? idx : (idx < 26 ? idx - 1 : (idx == 27 ? 25 : (idx == 30 ? 26 : 27))))
            }
            // Clamp to 0..27 so bits 36..63 cover all 28 Cyrillic buckets without collisions.
            t[0x80 + idx] = 1 &<< (36 &+ min(bucket, 27))
        }
        return t
    }()

    // Cyrillic (0x80..0x9F) -> Latin ASCII bytes matching original search.js
    static let cyrLatLen: [UInt8] = [
        1,1,1,1,1,1,2,1, 1,1,1,1,1,1,1,1,
        1,1,1,1,1,1,2,2, 2,4,0,1,0,1,2,2
    ]
    static let cyrLatBytes: [UInt8] = [
        97,0,0,0,   98,0,0,0,   118,0,0,0,  103,0,0,0,  100,0,0,0,  101,0,0,0,  122,104,0,0, 122,0,0,0,
        105,0,0,0,  105,0,0,0,  107,0,0,0,  108,0,0,0,  109,0,0,0,  110,0,0,0,  111,0,0,0,   112,0,0,0,
        114,0,0,0,  115,0,0,0,  116,0,0,0,  117,0,0,0,  102,0,0,0,  104,0,0,0,  116,115,0,0, 99,104,0,0,
        115,104,0,0, 115,104,99,104, 0,0,0,0, 121,0,0,0, 0,0,0,0,   101,0,0,0,  121,117,0,0, 121,97,0,0
    ]

    // Latin-1 Supplement (0xC3 0x80..0xBF) -> folded base ASCII letter (0 if non-letter)
    static let latin1Fold: [UInt8] = [
        97,97,97,97,97,97,97,99, 101,101,101,101,105,105,105,105,
        100,110,111,111,111,111,111,0, 111,117,117,117,117,121,112,115,
        97,97,97,97,97,97,97,99, 101,101,101,101,105,105,105,105,
        100,110,111,111,111,111,111,0, 111,117,117,117,117,121,112,121
    ]

    // Keyboard layout flip LUTs (single-byte direct map, zero allocations)
    private static let ruKeys: [UInt8] = [
        0x89,0x96,0x93,0x8A,0x85,0x8D,0x83,0x98,0x99,0x87,0x95,0x9A,
        0x94,0x9B,0x82,0x80,0x8F,0x90,0x8E,0x8B,0x84,0x86,0x9D,
        0x9F,0x97,0x91,0x8C,0x88,0x92,0x9C,0x81,0x9E
    ]
    private static let enKeys = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.".utf8)

    static let ruToEn: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 { t[i] = UInt8(i) }
        for i in 0..<ruKeys.count { t[Int(ruKeys[i])] = enKeys[i] }
        return t
    }()

    static let enToRu: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 { t[i] = UInt8(i) }
        for i in 0..<enKeys.count { t[Int(enKeys[i])] = ruKeys[i] }
        return t
    }()

    @inline(__always)
    static func foldInto(
        _ s1: String, _ s2: String?,
        rawOut: inout ContiguousArray<UInt8>,
        latOut: inout ContiguousArray<UInt8>,
        flipMap: UnsafePointer<UInt8>? = nil
    ) -> (rawMask: UInt64, latMask: UInt64) {
        var rawMask: UInt64 = 0
        var latMask: UInt64 = 0
        var needSpace = false
        let startRaw = rawOut.count
        var lastLat: UInt8 = 0

        @inline(__always)
        func emitMapped(_ rawByte: UInt8) {
            let b = flipMap != nil ? flipMap![Int(rawByte)] : rawByte
            let valid = (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || (b >= 0x80 && b <= 0x9F)
            guard valid else { needSpace = true; return }
            if needSpace && rawOut.count > startRaw {
                rawOut.append(0x20)
                latOut.append(0x20)
                lastLat = 0x20
            }
            needSpace = false
            rawOut.append(b)
            rawMask |= charBit[Int(b)]
            if b >= 0x80 {
                let idx = Int(b &- 0x80)
                let cnt = Int(cyrLatLen[idx])
                let base = idx &* 4
                for k in 0..<cnt {
                    var lb = cyrLatBytes[base &+ k]
                    if lb == 121 && (lastLat == 97 || lastLat == 101 || lastLat == 111) { lb = 105 }
                    latOut.append(lb)
                    latMask |= charBit[Int(lb)]
                    lastLat = lb
                }
            } else {
                var lb = b
                if lb == 121 && (lastLat == 97 || lastLat == 101 || lastLat == 111) { lb = 105 }
                latOut.append(lb)
                latMask |= charBit[Int(lb)]
                lastLat = lb
            }
        }

        @inline(__always)
        func feed(_ str: String) {
            var utf8 = str
            utf8.withUTF8 { buf in
                var i = 0
                let n = buf.count
                while i < n {
                    let b0 = buf[i]
                    if b0 < 0x80 {
                        let lc = (b0 >= 0x41 && b0 <= 0x5A) ? (b0 &+ 32) : b0
                        emitMapped(lc)
                        i &+= 1
                    } else if (b0 == 0xD0 || b0 == 0xD1) && i &+ 1 < n {
                        let b1 = buf[i &+ 1]
                        if b0 == 0xD0 {
                            if b1 == 0x81 { emitMapped(0x85) }
                            else if b1 >= 0x90 && b1 <= 0xAF { emitMapped(0x80 &+ (b1 &- 0x90)) }
                            else if b1 >= 0xB0 && b1 <= 0xBF { emitMapped(0x80 &+ (b1 &- 0xB0)) }
                            else { needSpace = true }
                        } else {
                            if b1 == 0x91 { emitMapped(0x85) }
                            else if b1 >= 0x80 && b1 <= 0x8F { emitMapped(0x90 &+ (b1 &- 0x80)) }
                            else { needSpace = true }
                        }
                        i &+= 2
                    } else if b0 == 0xC3 && i &+ 1 < n {
                        let b1 = buf[i &+ 1]
                        if b1 >= 0x80 && b1 <= 0xBF {
                            let folded = latin1Fold[Int(b1 &- 0x80)]
                            if folded != 0 { emitMapped(folded) } else { needSpace = true }
                        } else {
                            needSpace = true
                        }
                        i &+= 2
                    } else {
                        if (b0 & 0xE0) == 0xC0 { i &+= 2 }
                        else if (b0 & 0xF0) == 0xE0 { i &+= 3 }
                        else if (b0 & 0xF8) == 0xF0 { i &+= 4 }
                        else { i &+= 1 }
                        needSpace = true
                    }
                }
            }
        }

        feed(s1)
        if let s2 { needSpace = true; feed(s2) }
        return (rawMask, latMask)
    }
}

// Lazily builds the search index only when searching, keeping sort-only calls fast.
private final class IndexPool {
    private struct Slot {
        let tracks: [Track]
        var engine: PigeonholeEngine?
        var sortCache: [TrackSort: [Int]] = [:]
    }

    // Two hot slots: typically full library + offline library so switching never rebuilds.
    private var slots: [Slot] = []

    private func slotIndex(for tracks: [Track]) -> Int? {
        slots.firstIndex { $0.tracks == tracks }
    }

    func engine(for tracks: [Track]) -> PigeonholeEngine {
        if let idx = slotIndex(for: tracks) {
            if idx != 0 { slots.swapAt(0, idx) }
            if let existing = slots[0].engine { return existing }
            let built = PigeonholeEngine()
            built.build(tracks)
            slots[0].engine = built
            return built
        }
        let eng = PigeonholeEngine()
        eng.build(tracks)
        if slots.count >= 2 { slots.removeLast() }
        slots.insert(Slot(tracks: tracks, engine: eng), at: 0)
        return eng
    }

    func sort(_ tracks: [Track], by order: TrackSort, cacheable: Bool) -> [Track] {
        let permutation: [Int]
        if cacheable {
            if let idx = slotIndex(for: tracks) {
                if idx != 0 { slots.swapAt(0, idx) }
                if let cached = slots[0].sortCache[order], cached.count == tracks.count {
                    permutation = cached
                } else {
                    let computed = TrackSorter.sortedIndices(tracks, by: order)
                    slots[0].sortCache[order] = computed
                    permutation = computed
                }
            } else {
                let computed = TrackSorter.sortedIndices(tracks, by: order)
                if slots.count >= 2 { slots.removeLast() }
                slots.insert(Slot(tracks: tracks, engine: nil, sortCache: [order: computed]), at: 0)
                permutation = computed
            }
        } else {
            permutation = TrackSorter.sortedIndices(tracks, by: order)
        }
        var out: [Track] = []
        out.reserveCapacity(tracks.count)
        for p in permutation { out.append(tracks[p]) }
        return out
    }
}

// MARK: - Pigeonhole Bigram-Bitset + 64-bit Myers Engine

private struct DocMeta {
    var rawOff: UInt32
    var rawLen: UInt16
    var latOff: UInt32
    var latLen: UInt16
    var rawMask: UInt64
    var latMask: UInt64
}

private final class PigeonholeEngine {
    private var docCount = 0
    private var bitWords = 0
    private var docs: ContiguousArray<DocMeta> = []
    private var rawArena: ContiguousArray<UInt8> = []
    private var latArena: ContiguousArray<UInt8> = []
    private var bigramSlot = ContiguousArray<Int32>(repeating: -1, count: SearchTables.bigramSlots)
    private var bitsetPool: ContiguousArray<UInt64> = []
    private var unigramBits: ContiguousArray<UInt64> = []

    private var peq = ContiguousArray<UInt64>(repeating: 0, count: 256)
    private var candBits: ContiguousArray<UInt64> = []
    private var pieceBits: ContiguousArray<UInt64> = []
    private var bestScores: ContiguousArray<Double> = []
    private var touchedDocs: ContiguousArray<Int> = []
    private var wordScratch: ContiguousArray<Double> = []
    private var wordMarks: ContiguousArray<UInt32> = []
    private var markGen: UInt32 = 1

    // Cross-query 48-word true LRU cache.
    private var wordLRUKeys: [ContiguousArray<UInt8>] = []
    private var wordLRUValues: [ContiguousArray<UInt8>: [(Int, Double)]] = [:]

    func build(_ tracks: [Track]) {
        docCount = tracks.count
        bitWords = (docCount + 63) >> 6
        docs.removeAll(keepingCapacity: true)
        docs.reserveCapacity(docCount)
        rawArena.removeAll(keepingCapacity: true)
        rawArena.reserveCapacity(docCount * 40)
        latArena.removeAll(keepingCapacity: true)
        latArena.reserveCapacity(docCount * 44)
        wordLRUKeys.removeAll(keepingCapacity: true)
        wordLRUValues.removeAll(keepingCapacity: true)

        for i in 0..<SearchTables.bigramSlots { bigramSlot[i] = -1 }
        bitsetPool.removeAll(keepingCapacity: true)
        bitsetPool.reserveCapacity(1400 * max(1, bitWords))
        unigramBits = ContiguousArray<UInt64>(repeating: 0, count: SearchTables.alphabet * max(1, bitWords))

        if bestScores.count < docCount {
            bestScores = ContiguousArray<Double>(repeating: 1e9, count: docCount)
            wordScratch = ContiguousArray<Double>(repeating: 0, count: docCount)
            wordMarks = ContiguousArray<UInt32>(repeating: 0, count: docCount)
        }
        candBits = ContiguousArray<UInt64>(repeating: 0, count: max(1, bitWords))
        pieceBits = ContiguousArray<UInt64>(repeating: 0, count: max(1, bitWords))

        let bw = bitWords
        @inline(__always)
        func indexStream(_ arena: ContiguousArray<UInt8>, _ start: Int, _ end: Int, _ docIdx: Int) {
            let wordIdx = docIdx >> 6
            let bit: UInt64 = 1 &<< UInt64(docIdx & 63)
            var prevSym = 0
            var i = start
            while i < end {
                let s = Int(SearchTables.sym[Int(arena[i])])
                if s != 0 {
                    unigramBits[s &* bw &+ wordIdx] |= bit
                    if prevSym != 0 {
                        let key = prevSym &* SearchTables.alphabet &+ s
                        var slot = Int(bigramSlot[key])
                        if slot < 0 {
                            slot = bitsetPool.count
                            bigramSlot[key] = Int32(slot)
                            for _ in 0..<bw { bitsetPool.append(0) }
                        }
                        bitsetPool[slot &+ wordIdx] |= bit
                    }
                }
                prevSym = s
                i &+= 1
            }
        }

        for i in 0..<docCount {
            let t = tracks[i]
            let rOff = rawArena.count
            let lOff = latArena.count
            let (rm, lm) = SearchTables.foldInto(t.title, t.artist, rawOut: &rawArena, latOut: &latArena)
            let rEnd = rawArena.count
            let lEnd = latArena.count
            docs.append(DocMeta(
                rawOff: UInt32(rOff), rawLen: UInt16(min(65535, rEnd - rOff)),
                latOff: UInt32(lOff), latLen: UInt16(min(65535, lEnd - lOff)),
                rawMask: rm, latMask: lm
            ))
            indexStream(rawArena, rOff, rEnd, i)
            indexStream(latArena, lOff, lEnd, i)
        }
    }

    @inline(__always)
    private static func containsBytes(
        _ hay: UnsafePointer<UInt8>, _ hLen: Int,
        _ needle: UnsafePointer<UInt8>, _ nLen: Int
    ) -> Bool {
        if nLen == 0 { return true }
        if nLen > hLen { return false }
        let first = needle[0]
        let last = needle[nLen &- 1]
        let limit = hLen &- nLen
        var i = 0
        while i <= limit {
            if hay[i] == first && hay[i &+ nLen &- 1] == last {
                var k = 1
                while k < nLen &- 1 && hay[i &+ k] == needle[k] { k &+= 1 }
                if k >= nLen &- 1 { return true }
            }
            i &+= 1
        }
        return false
    }

    @inline(__always)
    private static func myersDist(
        _ text: UnsafePointer<UInt8>, _ tLen: Int,
        _ peq: UnsafePointer<UInt64>, _ m: Int, _ maxErr: Int
    ) -> Int {
        var pv: UInt64 = ~0
        var mv: UInt64 = 0
        let highBit: UInt64 = 1 &<< UInt64(m &- 1)
        var score = m
        var best = m
        var i = 0
        while i < tLen {
            let eq = peq[Int(text[i])]
            let xv = eq | mv
            let xh = (((eq & pv) &+ pv) ^ pv) | eq
            var ph = mv | ~(xh | pv)
            var mh = pv & xh
            if (ph & highBit) != 0 { score &+= 1 }
            else if (mh & highBit) != 0 {
                score &-= 1
                if score < best {
                    best = score
                    if best == 0 { return 0 }
                }
            }
            ph &<<= 1
            mh &<<= 1
            pv = mh | ~(xv | ph)
            mv = ph & xv
            i &+= 1
        }
        return best <= maxErr ? best : Int.max
    }

    func search(_ tracks: [Track], query: String) -> [Track] {
        var normRaw: ContiguousArray<UInt8> = []
        var normLat: ContiguousArray<UInt8> = []
        let (normRawMask, normLatMask) = SearchTables.foldInto(query, nil, rawOut: &normRaw, latOut: &normLat)
        guard docCount > 0 else { return [] }
        if normRaw.isEmpty {
            return tracks.filter {
                $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query)
            }
        }

        touchedDocs.removeAll(keepingCapacity: true)

        var variantList: [ContiguousArray<UInt8>] = []
        variantList.reserveCapacity(6)
        func addVariant(_ v: ContiguousArray<UInt8>) {
            guard !v.isEmpty else { return }
            if !variantList.contains(v) { variantList.append(v) }
        }
        addVariant(normRaw)
        addVariant(normLat)

        SearchTables.ruToEn.withUnsafeBufferPointer { map in
            var r1: ContiguousArray<UInt8> = [], l1: ContiguousArray<UInt8> = []
            _ = SearchTables.foldInto(query, nil, rawOut: &r1, latOut: &l1, flipMap: map.baseAddress)
            addVariant(r1); addVariant(l1)
        }
        SearchTables.enToRu.withUnsafeBufferPointer { map in
            var r2: ContiguousArray<UInt8> = [], l2: ContiguousArray<UInt8> = []
            _ = SearchTables.foldInto(query, nil, rawOut: &r2, latOut: &l2, flipMap: map.baseAddress)
            addVariant(r2); addVariant(l2)
        }

        let bw = bitWords
        let n = docCount

        docs.withUnsafeBufferPointer { docsBuf in
            rawArena.withUnsafeBufferPointer { rawBuf in
                latArena.withUnsafeBufferPointer { latBuf in
                    peq.withUnsafeMutableBufferPointer { peqBuf in
                        bigramSlot.withUnsafeBufferPointer { bgSlotBuf in
                            bitsetPool.withUnsafeBufferPointer { poolBuf in
                                unigramBits.withUnsafeBufferPointer { uniBuf in
                                    candBits.withUnsafeMutableBufferPointer { candBuf in
                                        pieceBits.withUnsafeMutableBufferPointer { pieceBuf in
                                            let docsPtr = docsBuf.baseAddress!
                                            guard let rawPtr = rawBuf.baseAddress else { return }
                                            let latPtr = latBuf.baseAddress ?? rawPtr
                                            let peqPtr = peqBuf.baseAddress!
                                            let bgPtr = bgSlotBuf.baseAddress!
                                            let poolPtr = poolBuf.baseAddress
                                            let uniPtr = uniBuf.baseAddress!
                                            let candPtr = candBuf.baseAddress!
                                            let piecePtr = pieceBuf.baseAddress!

                                            @inline(__always)
                                            func buildCandidates(_ wPtr: UnsafePointer<UInt8>, _ m: Int, _ maxErr: Int) -> Bool {
                                                if m == 3 && maxErr == 1 {
                                                    let s0 = Int(SearchTables.sym[Int(wPtr[0])])
                                                    let s1 = Int(SearchTables.sym[Int(wPtr[1])])
                                                    let s2 = Int(SearchTables.sym[Int(wPtr[2])])
                                                    guard s0 != 0 && s1 != 0 && s2 != 0 else { return false }
                                                    let o0 = s0 &* bw, o1 = s1 &* bw, o2 = s2 &* bw
                                                    var anyBit: UInt64 = 0
                                                    for w in 0..<bw {
                                                        let u0 = uniPtr[o0 &+ w], u1 = uniPtr[o1 &+ w], u2 = uniPtr[o2 &+ w]
                                                        let v = (u0 & u1) | (u1 & u2) | (u0 & u2)
                                                        candPtr[w] = v
                                                        anyBit |= v
                                                    }
                                                    return anyBit != 0
                                                }

                                                let pieces = maxErr + 1
                                                for w in 0..<bw { candPtr[w] = 0 }
                                                var anyBit: UInt64 = 0
                                                for p in 0..<pieces {
                                                    let pStart = (p * m) / pieces
                                                    let pEnd = ((p + 1) * m) / pieces
                                                    let pLen = pEnd - pStart
                                                    if pLen <= 0 { continue }
                                                    if pLen == 1 {
                                                        let s = Int(SearchTables.sym[Int(wPtr[pStart])])
                                                        if s == 0 { continue }
                                                        let uOff = s &* bw
                                                        for w in 0..<bw {
                                                            let v = uniPtr[uOff &+ w]
                                                            candPtr[w] |= v
                                                            anyBit |= v
                                                        }
                                                    } else {
                                                        let s0 = Int(SearchTables.sym[Int(wPtr[pStart])])
                                                        let s1 = Int(SearchTables.sym[Int(wPtr[pStart &+ 1])])
                                                        let slot0 = Int(bgPtr[s0 &* SearchTables.alphabet &+ s1])
                                                        if slot0 < 0 { continue }
                                                        guard let pool = poolPtr else { continue }
                                                        for w in 0..<bw { piecePtr[w] = pool[slot0 &+ w] }
                                                        var alive = true
                                                        var pos = pStart &+ 1
                                                        while pos &+ 1 < pEnd {
                                                            let sa = Int(SearchTables.sym[Int(wPtr[pos])])
                                                            let sb = Int(SearchTables.sym[Int(wPtr[pos &+ 1])])
                                                            let slot = Int(bgPtr[sa &* SearchTables.alphabet &+ sb])
                                                            if slot < 0 { alive = false; break }
                                                            var nonZero: UInt64 = 0
                                                            for w in 0..<bw {
                                                                let v = piecePtr[w] & pool[slot &+ w]
                                                                piecePtr[w] = v
                                                                nonZero |= v
                                                            }
                                                            if nonZero == 0 { alive = false; break }
                                                            pos &+= 1
                                                        }
                                                        if alive {
                                                            for w in 0..<bw {
                                                                let v = piecePtr[w]
                                                                candPtr[w] |= v
                                                                anyBit |= v
                                                            }
                                                        }
                                                    }
                                                }
                                                return anyBit != 0
                                            }

                                            func matchWord(_ word: ContiguousArray<UInt8>) -> [(Int, Double)] {
                                                if let cached = wordLRUValues[word] {
                                                    if let idx = wordLRUKeys.firstIndex(of: word), idx != wordLRUKeys.count - 1 {
                                                        wordLRUKeys.remove(at: idx)
                                                        wordLRUKeys.append(word)
                                                    }
                                                    return cached
                                                }
                                                let m = min(word.count, 64)
                                                let maxErr = m <= 2 ? 0 : Int(Double(m) * 0.34)
                                                let invM = 1.0 / Double(m)
                                                var hits: [(Int, Double)] = []

                                                if m == 1 {
                                                    let s = Int(SearchTables.sym[Int(word[0])])
                                                    if s != 0 {
                                                        hits.reserveCapacity(128)
                                                        let uOff = s &* bw
                                                        for wordIdx in 0..<bw {
                                                            var bits = uniPtr[uOff &+ wordIdx]
                                                            let baseDoc = wordIdx &<< 6
                                                            while bits != 0 {
                                                                let tz = bits.trailingZeroBitCount
                                                                bits &= bits &- 1
                                                                let i = baseDoc &+ tz
                                                                if i >= n { break }
                                                                hits.append((i, 0.0))
                                                            }
                                                        }
                                                    }
                                                } else {
                                                    hits.reserveCapacity(32)
                                                    word.withUnsafeBufferPointer { wBuf in
                                                        let wPtr = wBuf.baseAddress!
                                                        guard buildCandidates(wPtr, m, maxErr) else { return }

                                                        var wMask: UInt64 = 0
                                                        for k in 0..<m {
                                                            let b = wPtr[k]
                                                            wMask |= SearchTables.charBit[Int(b)]
                                                            if maxErr > 0 { peqPtr[Int(b)] |= (1 &<< UInt64(k)) }
                                                        }
                                                        let isPureASCII = (wMask >> 36) == 0

                                                        if maxErr == 0 {
                                                            for wordIdx in 0..<bw {
                                                                var bits = candPtr[wordIdx]
                                                                let baseDoc = wordIdx &<< 6
                                                                while bits != 0 {
                                                                    let tz = bits.trailingZeroBitCount
                                                                    bits &= bits &- 1
                                                                    let i = baseDoc &+ tz
                                                                    if i >= n { break }
                                                                    let d = docsPtr[i]
                                                                    var matched = false
                                                                    if (d.rawMask & wMask) == wMask {
                                                                        matched = Self.containsBytes(rawPtr.advanced(by: Int(d.rawOff)), Int(d.rawLen), wPtr, m)
                                                                    }
                                                                    if !matched && isPureASCII && (d.latMask & wMask) == wMask {
                                                                        matched = Self.containsBytes(latPtr.advanced(by: Int(d.latOff)), Int(d.latLen), wPtr, m)
                                                                    }
                                                                    if matched { hits.append((i, 0.0)) }
                                                                }
                                                            }
                                                        } else {
                                                            for wordIdx in 0..<bw {
                                                                var bits = candPtr[wordIdx]
                                                                let baseDoc = wordIdx &<< 6
                                                                while bits != 0 {
                                                                    let tz = bits.trailingZeroBitCount
                                                                    bits &= bits &- 1
                                                                    let i = baseDoc &+ tz
                                                                    if i >= n { break }
                                                                    let d = docsPtr[i]
                                                                    var bestD = Int.max
                                                                    if (wMask & ~d.rawMask).nonzeroBitCount <= maxErr {
                                                                        if (d.rawMask & wMask) == wMask && Self.containsBytes(rawPtr.advanced(by: Int(d.rawOff)), Int(d.rawLen), wPtr, m) {
                                                                            bestD = 0
                                                                        } else {
                                                                            bestD = Self.myersDist(rawPtr.advanced(by: Int(d.rawOff)), Int(d.rawLen), peqPtr, m, maxErr)
                                                                        }
                                                                    }
                                                                    if bestD > 0 && isPureASCII && (wMask & ~d.latMask).nonzeroBitCount <= maxErr {
                                                                        if (d.latMask & wMask) == wMask && Self.containsBytes(latPtr.advanced(by: Int(d.latOff)), Int(d.latLen), wPtr, m) {
                                                                            bestD = 0
                                                                        } else {
                                                                            let ld = Self.myersDist(latPtr.advanced(by: Int(d.latOff)), Int(d.latLen), peqPtr, m, min(maxErr, bestD - 1))
                                                                            if ld < bestD { bestD = ld }
                                                                        }
                                                                    }
                                                                    if bestD <= maxErr {
                                                                        hits.append((i, Double(bestD) * invM))
                                                                    }
                                                                }
                                                            }
                                                            for k in 0..<m { peqPtr[Int(wPtr[k])] = 0 }
                                                        }
                                                    }
                                                }

                                                if wordLRUKeys.count >= 48 {
                                                    let oldest = wordLRUKeys.removeFirst()
                                                    wordLRUValues.removeValue(forKey: oldest)
                                                }
                                                wordLRUKeys.append(word)
                                                wordLRUValues[word] = hits
                                                return hits
                                            }

                                            normRaw.withUnsafeBufferPointer { nrBuf in
                                                normLat.withUnsafeBufferPointer { nlBuf in
                                                    let nrPtr = nrBuf.baseAddress!, nrLen = nrBuf.count
                                                    let nlPtr = nlBuf.baseAddress ?? nrPtr, nlLen = nlBuf.count
                                                    let singleCharRaw = nrLen == 1
                                                    let singleCharLat = nlLen == 1

                                                    func recordHit(_ idx: Int, _ score: Double) {
                                                        let d = docsPtr[idx]
                                                        var boost = 0.0
                                                        if (d.rawMask & normRawMask) == normRawMask &&
                                                            (singleCharRaw || Self.containsBytes(rawPtr.advanced(by: Int(d.rawOff)), Int(d.rawLen), nrPtr, nrLen)) {
                                                            boost = -2.0
                                                        } else if nlLen > 0 && (d.latMask & normLatMask) == normLatMask &&
                                                            (singleCharLat || Self.containsBytes(latPtr.advanced(by: Int(d.latOff)), Int(d.latLen), nlPtr, nlLen)) {
                                                            boost = -1.0
                                                        }
                                                        let val = boost + score
                                                        if bestScores[idx] >= 1e8 {
                                                            bestScores[idx] = val
                                                            touchedDocs.append(idx)
                                                        } else if val < bestScores[idx] {
                                                            bestScores[idx] = val
                                                        }
                                                    }

                                                    for cand in variantList {
                                                        var words: [ContiguousArray<UInt8>] = []
                                                        var ws = 0
                                                        for i in 0...cand.count {
                                                            if i == cand.count || cand[i] == 0x20 {
                                                                if i > ws { words.append(ContiguousArray(cand[ws..<i])) }
                                                                ws = i + 1
                                                            }
                                                        }
                                                        if words.isEmpty { continue }
                                                        if words.count == 1 {
                                                            for (idx, sc) in matchWord(words[0]) { recordHit(idx, sc) }
                                                        } else {
                                                            var sets = words.map(matchWord)
                                                            if sets.contains(where: { $0.isEmpty }) { continue }
                                                            sets.sort { $0.count < $1.count }
                                                            if markGen >= UInt32.max - UInt32(sets.count) - 2 {
                                                                for i in 0..<n { wordMarks[i] = 0 }
                                                                markGen = 1
                                                            } else {
                                                                markGen &+= 1
                                                            }
                                                            let g0 = markGen
                                                            for (idx, sc) in sets[0] {
                                                                wordMarks[idx] = g0
                                                                wordScratch[idx] = sc
                                                            }
                                                            var active = sets[0].map(\.0)
                                                            var nextActive: [Int] = []
                                                            for sIdx in 1..<sets.count {
                                                                markGen &+= 1
                                                                let prevG = markGen &- 1
                                                                let curG = markGen
                                                                nextActive.removeAll(keepingCapacity: true)
                                                                for (idx, sc) in sets[sIdx] {
                                                                    if wordMarks[idx] == prevG {
                                                                        wordMarks[idx] = curG
                                                                        wordScratch[idx] += sc
                                                                        nextActive.append(idx)
                                                                    }
                                                                }
                                                                active = nextActive
                                                                if active.isEmpty { break }
                                                            }
                                                            let invWords = 1.0 / Double(sets.count)
                                                            for idx in active { recordHit(idx, wordScratch[idx] * invWords) }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        touchedDocs.sort { bestScores[$0] < bestScores[$1] }
        var output: [Track] = []
        output.reserveCapacity(touchedDocs.count)
        for idx in touchedDocs {
            output.append(tracks[idx])
            bestScores[idx] = 1e9
        }
        return output
    }
}

// MARK: - Precomputed Key Fast Track Sorter

private enum TrackSorter {
    private struct TextKey {
        var index: Int
        var prefix: UInt64
        var bytes: ContiguousArray<UInt8>
    }

    @inline(__always)
    private static func parseISOTimestamp(_ s: String?) -> Int64 {
        guard var s, s.utf8.count >= 10 else { return Int64.min }
        return s.withUTF8 { b in
            let n = b.count
            @inline(__always) func d2(_ i: Int) -> Int64? {
                guard i &+ 1 < n, b[i] >= 48, b[i] <= 57, b[i &+ 1] >= 48, b[i &+ 1] <= 57 else { return nil }
                return Int64(b[i] &- 48) &* 10 &+ Int64(b[i &+ 1] &- 48)
            }
            guard let yHi = d2(0), let yLo = d2(2), b[4] == 45,
                  let mo = d2(5), b[7] == 45, let day = d2(8) else { return Int64.min }
            let y = yHi &* 100 &+ yLo
            let h = n >= 13 ? (d2(11) ?? 0) : 0
            let mi = n >= 16 ? (d2(14) ?? 0) : 0
            let sec = n >= 19 ? (d2(17) ?? 0) : 0
            var frac: Int64 = 0
            if n > 20 && b[19] == 46 {
                var mult: Int64 = 100_000
                var j = 20
                while j < n && mult > 0 && b[j] >= 48 && b[j] <= 57 {
                    frac &+= Int64(b[j] &- 48) &* mult
                    mult /= 10
                    j &+= 1
                }
            }
            let date = (y * 13 + mo) * 32 + day
            let time = (h * 60 + mi) * 60 + sec
            return (date * 86_400 + time) * 1_000_000 + frac
        }
    }

    // Produces a case-folded UTF-8 key with natural numeric ordering (e.g. "2" < "10").
    @inline(__always)
    private static func makeTextKey(_ s: String, index: Int) -> TextKey {
        var key: ContiguousArray<UInt8> = []
        key.reserveCapacity(s.utf8.count + 4)
        var copy = s
        copy.withUTF8 { buf in
            var i = 0
            let n = buf.count
            while i < n {
                let b0 = buf[i]
                if b0 >= 48 && b0 <= 57 {
                    var z = i
                    while z < n && buf[z] == 48 { z &+= 1 }
                    var end = z
                    while end < n && buf[end] >= 48 && buf[end] <= 57 { end &+= 1 }
                    let sigLen = end - z
                    key.append(48)
                    key.append(UInt8(min(255, sigLen)))
                    if sigLen == 0 {
                        key.append(48)
                    } else {
                        var k = z
                        while k < end { key.append(buf[k]); k &+= 1 }
                    }
                    i = end
                } else if b0 < 0x80 {
                    key.append((b0 >= 0x41 && b0 <= 0x5A) ? (b0 &+ 32) : b0)
                    i &+= 1
                } else if b0 == 0xC3 && i &+ 1 < n {
                    let b1 = buf[i &+ 1]
                    if b1 >= 0x80 && b1 <= 0xBF {
                        let folded = SearchTables.latin1Fold[Int(b1 &- 0x80)]
                        if folded != 0 {
                            key.append(folded)
                        } else {
                            key.append(b0); key.append(b1)
                        }
                    } else {
                        key.append(b0); key.append(b1)
                    }
                    i &+= 2
                } else if b0 == 0xD0 && i &+ 1 < n {
                    let b1 = buf[i &+ 1]
                    if b1 == 0x81 { key.append(0xD0); key.append(0xB5) }
                    else if b1 >= 0x90 && b1 <= 0x9F { key.append(0xD0); key.append(b1 &+ 0x20) }
                    else if b1 >= 0xA0 && b1 <= 0xAF { key.append(0xD1); key.append(b1 &- 0x20) }
                    else { key.append(b0); key.append(b1) }
                    i &+= 2
                } else if b0 == 0xD1 && i &+ 1 < n && buf[i &+ 1] == 0x91 {
                    key.append(0xD0); key.append(0xB5)
                    i &+= 2
                } else {
                    key.append(b0)
                    i &+= 1
                }
            }
        }
        var prefix: UInt64 = 0
        let take = min(8, key.count)
        for k in 0..<take {
            prefix |= UInt64(key[k]) << UInt64((7 - k) * 8)
        }
        return TextKey(index: index, prefix: prefix, bytes: key)
    }

    static func sortedIndices(_ tracks: [Track], by order: TrackSort) -> [Int] {
        let count = tracks.count
        switch order {
        case .recent, .oldest:
            let dates = tracks.map { parseISOTimestamp($0.addedAt) }
            return tracks.indices.sorted { lhs, rhs in
                let a = dates[lhs], b = dates[rhs]
                if a == b { return false }
                if a == Int64.min || b == Int64.min { return b == Int64.min }
                return order == .recent ? a > b : a < b
            }
        case .title:
            var keys: [TextKey] = []
            keys.reserveCapacity(count)
            for i in 0..<count { keys.append(makeTextKey(tracks[i].title, index: i)) }
            keys.sort { a, b in
                if a.prefix != b.prefix { return a.prefix < b.prefix }
                return a.bytes.lexicographicallyPrecedes(b.bytes)
            }
            return keys.map(\.index)
        case .artist:
            var keys: [TextKey] = []
            keys.reserveCapacity(count)
            for i in 0..<count { keys.append(makeTextKey(tracks[i].artist, index: i)) }
            keys.sort { a, b in
                if a.prefix != b.prefix { return a.prefix < b.prefix }
                return a.bytes.lexicographicallyPrecedes(b.bytes)
            }
            return keys.map(\.index)
        case .downloaded:
            var keys: [(Int64, Int)] = []
            keys.reserveCapacity(count)
            for i in 0..<count { keys.append((parseISOTimestamp(tracks[i].downloadedAt), i)) }
            keys.sort { $0.0 > $1.0 }
            return keys.map(\.1)
        case .released:
            var keys: [(Int, Int)] = []
            keys.reserveCapacity(count)
            for i in 0..<count { keys.append((tracks[i].releasedAt ?? Int.min, i)) }
            keys.sort { $0.0 > $1.0 }
            return keys.map(\.1)
        case .short:
            var keys: [(Double, Int)] = []
            keys.reserveCapacity(count)
            for i in 0..<count {
                let value = tracks[i].duration.flatMap { $0.isFinite ? $0 : nil } ?? .greatestFiniteMagnitude
                keys.append((value, i))
            }
            keys.sort { $0.0 < $1.0 }
            return keys.map(\.1)
        case .long:
            var keys: [(Double, Int)] = []
            keys.reserveCapacity(count)
            for i in 0..<count {
                let value = tracks[i].duration.flatMap { $0.isFinite ? $0 : nil } ?? -Double.greatestFiniteMagnitude
                keys.append((value, i))
            }
            keys.sort { $0.0 > $1.0 }
            return keys.map(\.1)
        case .likes:
            struct LikeKey {
                var index: Int
                var localOnly: Bool
                var pos: Int
                var ts: Int64
            }
            var keys: [LikeKey] = []
            keys.reserveCapacity(count)
            for i in 0..<count {
                let t = tracks[i]
                let local = t.localOnly ?? false
                let ts = local ? parseISOTimestamp(t.addedAt) : parseISOTimestamp(t.likedAt ?? t.addedAt)
                keys.append(LikeKey(index: i, localOnly: local, pos: t.likesPosition ?? Int.max, ts: ts))
            }
            keys.sort { a, b in
                if a.localOnly != b.localOnly { return a.localOnly }
                if a.localOnly { return a.ts > b.ts }
                return a.pos == b.pos ? a.ts > b.ts : a.pos < b.pos
            }
            return keys.map(\.index)
        }
    }
}
