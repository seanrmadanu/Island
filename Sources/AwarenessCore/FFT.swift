import Foundation

/// Iterative radix-2 complex FFT. Pure Swift so the core module has no platform dependencies.
/// Only used when a call-out is detected, so simplicity beats raw speed here.
public final class FFT {
    public let size: Int
    private let cosTable: [Double]
    private let sinTable: [Double]
    private let bitReverse: [Int]

    public init(size: Int) {
        precondition(size >= 2 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        let half = size / 2
        cosTable = (0..<half).map { cos(-2.0 * Double.pi * Double($0) / Double(size)) }
        sinTable = (0..<half).map { sin(-2.0 * Double.pi * Double($0) / Double(size)) }
        let bits = size.trailingZeroBitCount
        bitReverse = (0..<size).map { i in
            var r = 0
            var v = i
            for _ in 0..<bits { r = (r << 1) | (v & 1); v >>= 1 }
            return r
        }
    }

    /// In-place transform. The inverse includes the 1/N scale.
    public func transform(_ re: inout [Double], _ im: inout [Double], inverse: Bool) {
        precondition(re.count == size && im.count == size)
        let n = size
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                for i in 0..<n {
                    let j = bitReverse[i]
                    if j > i {
                        rp.swapAt(i, j)
                        ip.swapAt(i, j)
                    }
                }
                cosTable.withUnsafeBufferPointer { ct in
                    sinTable.withUnsafeBufferPointer { st in
                        var len = 2
                        while len <= n {
                            let half = len / 2
                            let step = n / len
                            var start = 0
                            while start < n {
                                var t = 0
                                for k in 0..<half {
                                    let wr = ct[t]
                                    let wi = inverse ? -st[t] : st[t]
                                    let a = start + k
                                    let b = a + half
                                    let tr = rp[b] * wr - ip[b] * wi
                                    let ti = rp[b] * wi + ip[b] * wr
                                    rp[b] = rp[a] - tr
                                    ip[b] = ip[a] - ti
                                    rp[a] += tr
                                    ip[a] += ti
                                    t += step
                                }
                                start += len
                            }
                            len <<= 1
                        }
                    }
                }
                if inverse {
                    let scale = 1.0 / Double(n)
                    for i in 0..<n {
                        rp[i] *= scale
                        ip[i] *= scale
                    }
                }
            }
        }
    }

    public static func nextPowerOfTwo(atLeast n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return p
    }
}
