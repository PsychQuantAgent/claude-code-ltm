import Foundation

/// 要在位元組裡找的一串東西。
///
/// ASCII 字母不分大小寫：`folded` 存小寫形，`mask` 在字母的位置是 0x20。`(位元組 | mask) == folded` 對字母只有
/// 大小寫兩種位元組成立，對其他位元組（mask 是 0）就是相等，所以這個比對是精確的，不是近似。
struct ByteNeedle: Sendable, Equatable {
    let folded: [UInt8]
    let mask: [UInt8]
    /// 先比哪兩個位置。中文的第一個位元組重複率太高，所以取最後一個位元組，以及前一個字的最後一個位元組。
    let probes: (first: Int, second: Int)

    var count: Int { folded.count }

    init(_ bytes: [(byte: UInt8, foldsCase: Bool)]) {
        precondition(!bytes.isEmpty, "空的 needle 到處都命中；呼叫端要先擋掉")
        mask = bytes.map { $0.foldsCase && Self.isASCIILetter($0.byte) ? 0x20 : 0 }
        folded = zip(bytes, mask).map { $0.byte | $1 }
        let last = bytes.count - 1
        let previous = bytes[last].byte >= 0x80 && last >= 3 ? last - 3 : max(0, last - 1)
        probes = (previous, last)
    }

    init(text: String) { self.init(text.utf8.map { ($0, true) }) }

    static func == (a: ByteNeedle, b: ByteNeedle) -> Bool { a.folded == b.folded && a.mask == b.mask }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    /// `base[from..<to]` 裡第一次出現的位置。只讀這個範圍。
    @inline(__always)
    func firstOccurrence(in base: UnsafePointer<UInt8>, from: Int, to: Int) -> Int? {
        folded.withUnsafeBufferPointer { low in
            mask.withUnsafeBufferPointer { mask in
                Self.search(base, from, to, low, mask, probes.first, probes.second)
            }
        }
    }

    private static func search(
        _ base: UnsafePointer<UInt8>, _ from: Int, _ to: Int,
        _ low: UnsafeBufferPointer<UInt8>, _ mask: UnsafeBufferPointer<UInt8>, _ p: Int, _ q: Int
    ) -> Int? {
        let count = low.count
        let raw = UnsafeRawPointer(base)
        let lowP = SIMD16<UInt8>(repeating: low[p]), maskP = SIMD16<UInt8>(repeating: mask[p])
        let lowQ = SIMD16<UInt8>(repeating: low[q]), maskQ = SIMD16<UInt8>(repeating: mask[q])

        @inline(__always) func matches(at start: Int) -> Bool {
            var k = 0
            while k < count {
                if (base[start + k] | mask[k]) != low[k] { return false }
                k += 1
            }
            return true
        }
        /// 兩個探測位置都相符的地方是 0。
        @inline(__always) func lane(_ start: Int) -> SIMD16<UInt8> {
            let a = (raw + start + p).loadUnaligned(as: SIMD16<UInt8>.self) | maskP
            let b = (raw + start + q).loadUnaligned(as: SIMD16<UInt8>.self) | maskQ
            return (a ^ lowP) | (b ^ lowQ)
        }

        var i = from
        // 一次看 64 個起點。最遠讀到 i + 63 + q < i + 64 + count <= to，所以不會越界。
        while i + 64 + count <= to {
            let nearest = pointwiseMin(
                pointwiseMin(lane(i), lane(i + 16)), pointwiseMin(lane(i + 32), lane(i + 48)))
            if nearest.min() == 0 {
                for quarter in stride(from: i, to: i + 64, by: 16) {
                    let candidates = lane(quarter)
                    guard candidates.min() == 0 else { continue }
                    for k in 0..<16 where candidates[k] == 0 && matches(at: quarter + k) { return quarter + k }
                }
            }
            i += 64
        }
        while i + count <= to {
            if matches(at: i) { return i }
            i += 1
        }
        return nil
    }
}
