import Foundation

/// Pure-Foundation streaming FIPS 180-4 SHA-256 hasher so Domain, Infrastructure, and Features
/// compute deterministic 256-bit content/path digests without importing platform crypto frameworks.
public struct SHA256Hasher: Sendable {
    private static let k: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5,
        0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
        0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
        0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
        0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
        0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3,
        0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5,
        0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
        0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    private var h0: UInt32 = 0x6a09_e667
    private var h1: UInt32 = 0xbb67_ae85
    private var h2: UInt32 = 0x3c6e_f372
    private var h3: UInt32 = 0xa54f_f53a
    private var h4: UInt32 = 0x510e_527f
    private var h5: UInt32 = 0x9b05_688c
    private var h6: UInt32 = 0x1f83_d9ab
    private var h7: UInt32 = 0x5be0_cd19

    private var buffer = [UInt8]()
    private var totalBytes: UInt64 = 0

    public init() {
        buffer.reserveCapacity(64)
    }

    public static func hex(of data: Data) -> String {
        var hasher = Self()
        hasher.update(data)
        return hasher.finalizeHex()
    }

    public static func hex(of string: String) -> String {
        hex(of: Data(string.utf8))
    }

    public mutating func update(_ data: Data) {
        guard !data.isEmpty else { return }
        totalBytes &+= UInt64(data.count)
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            let count = rawBuffer.count

            if !buffer.isEmpty {
                let needed = min(64 - buffer.count, count)
                buffer.append(contentsOf: UnsafeBufferPointer(start: base, count: needed))
                offset += needed
                if buffer.count == 64 {
                    buffer.withUnsafeBufferPointer { ptr in
                        if let b = ptr.baseAddress { compressBlock(b) }
                    }
                    buffer.removeAll(keepingCapacity: true)
                }
            }

            while offset + 64 <= count {
                compressBlock(base.advanced(by: offset))
                offset += 64
            }

            if offset < count {
                buffer.append(
                    contentsOf: UnsafeBufferPointer(start: base.advanced(by: offset), count: count - offset))
            }
        }
    }

    public mutating func finalizeHex() -> String {
        var tail = buffer
        tail.append(0x80)
        while (tail.count % 64) != 56 {
            tail.append(0x00)
        }
        let bitLength = totalBytes &* 8
        for shift in stride(from: 56, through: 0, by: -8) {
            tail.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }
        tail.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            var idx = 0
            while idx < ptr.count {
                compressBlock(base.advanced(by: idx))
                idx += 64
            }
        }
        let words = [h0, h1, h2, h3, h4, h5, h6, h7]
        var hexChars = [UInt8]()
        hexChars.reserveCapacity(64)
        let alphabet: [UInt8] = Array("0123456789abcdef".utf8)
        for word in words {
            for shift in stride(from: 24, through: 0, by: -8) {
                let byte = Int((word >> UInt32(shift)) & 0xff)
                hexChars.append(alphabet[byte >> 4])
                hexChars.append(alphabet[byte & 0x0f])
            }
        }
        return String(decoding: hexChars, as: UTF8.self)
    }

    private mutating func compressBlock(_ block: UnsafePointer<UInt8>) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            let j = i * 4
            w[i] =
                (UInt32(block[j]) << 24)
                | (UInt32(block[j + 1]) << 16)
                | (UInt32(block[j + 2]) << 8)
                | UInt32(block[j + 3])
        }
        for i in 16..<64 {
            let v15 = w[i - 15]
            let s0 = ror(v15, 7) ^ ror(v15, 18) ^ (v15 >> 3)
            let v2 = w[i - 2]
            let s1 = ror(v2, 17) ^ ror(v2, 19) ^ (v2 >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }

        var a = h0
        var b = h1
        var c = h2
        var d = h3
        var e = h4
        var f = h5
        var g = h6
        var h = h7

        for i in 0..<64 {
            let s1 = ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)
            let ch = (e & f) ^ ((~e) & g)
            let temp1 = h &+ s1 &+ ch &+ Self.k[i] &+ w[i]
            let s0 = ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ maj

            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }

        h0 &+= a
        h1 &+= b
        h2 &+= c
        h3 &+= d
        h4 &+= e
        h5 &+= f
        h6 &+= g
        h7 &+= h
    }

    @inline(__always)
    private func ror(_ value: UInt32, _ bits: UInt32) -> UInt32 {
        (value >> bits) | (value << (32 - bits))
    }
}
