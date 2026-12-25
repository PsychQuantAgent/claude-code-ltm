import Foundation
import LTMTestSupport
import Testing

@testable import LTMSearch

/// 一個位元組一個位元組比的版本，拿來對答案。
private func naive(_ needle: ByteNeedle, _ hay: [UInt8], _ from: Int, _ to: Int) -> Int? {
    guard to - from >= needle.count else { return nil }
    return (from...(to - needle.count)).first { start in
        (0..<needle.count).allSatisfy { hay[start + $0] | needle.mask[$0] == needle.folded[$0] }
    }
}

@Test("位元組比對與逐一比對的結果相同：隨機內容、隨機範圍，針落在 SIMD 區塊邊界的兩側")
func findsWhatANaiveSearchFinds() {
    var random = SeededGenerator(seed: 91)
    // 字母表刻意很小，才會常常命中與差一點命中。
    let alphabet: [UInt8] = [0x61, 0x41, 0x62, 0x20, 0xE6, 0xAA, 0xA2]
    for _ in 0..<4_000 {
        let hay = (0..<Int.random(in: 0...300, using: &random)).map { _ in alphabet.randomElement(using: &random)! }
        let needle = ByteNeedle((0..<Int.random(in: 1...9, using: &random)).map { _ in
            (alphabet.randomElement(using: &random)!, Bool.random(using: &random))
        })
        let from = Int.random(in: 0...hay.count, using: &random)
        let to = Int.random(in: from...hay.count, using: &random)
        // 複本剛好配置到大小，越界讀取在 Address Sanitizer 底下會被抓到。
        let found = hay.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.flatMap { needle.firstOccurrence(in: $0, from: from, to: to) }
        }
        #expect(found == naive(needle, hay, from, to))
    }
}

@Test("範圍以外的命中不算")
func ignoresOccurrencesOutsideTheRange() {
    let hay = Array("zebra ................................................................ zebra".utf8)
    let needle = ByteNeedle(text: "zebra")
    hay.withUnsafeBufferPointer { buffer in
        #expect(needle.firstOccurrence(in: buffer.baseAddress!, from: 0, to: 5) == 0)
        #expect(needle.firstOccurrence(in: buffer.baseAddress!, from: 1, to: buffer.count - 1) == nil)
        #expect(needle.firstOccurrence(in: buffer.baseAddress!, from: 1, to: buffer.count) == buffer.count - 5)
    }
}

@Test("只有 ASCII 字母不分大小寫：@ 與反引號只差 0x20，不能互相命中")
func foldsLettersOnly() {
    let hay = Array("`ab [CD".utf8)
    hay.withUnsafeBufferPointer { buffer in
        #expect(ByteNeedle(text: "@AB").firstOccurrence(in: buffer.baseAddress!, from: 0, to: buffer.count) == nil)
        #expect(ByteNeedle(text: "`AB").firstOccurrence(in: buffer.baseAddress!, from: 0, to: buffer.count) == 0)
        #expect(ByteNeedle(text: "{cd").firstOccurrence(in: buffer.baseAddress!, from: 0, to: buffer.count) == nil)
        #expect(ByteNeedle(text: "[cd").firstOccurrence(in: buffer.baseAddress!, from: 0, to: buffer.count) == 4)
    }
}
