import Foundation

/// Keeps the last few seconds of multichannel audio so that, once speech recognition spots a
/// call-out, we can go back and run direction finding on exactly that stretch of audio.
/// Frames are addressed by an absolute counter that starts at 0 when capture starts.
public final class MultiChannelRingBuffer {
    public let channelCount: Int
    public let capacity: Int
    private var storage: [[Float]]
    private var written: Int64 = 0
    private let lock = NSLock()

    public init(channelCount: Int, capacity: Int) {
        precondition(channelCount > 0 && capacity > 0)
        self.channelCount = channelCount
        self.capacity = capacity
        storage = Array(repeating: [Float](repeating: 0, count: capacity), count: channelCount)
    }

    /// Total frames ever written; also the absolute index of the next frame.
    public var totalFrames: Int64 {
        lock.lock(); defer { lock.unlock() }
        return written
    }

    /// Appends `frames` frames. `sample(channel, frame)` supplies each value.
    /// Returns the absolute index of the first appended frame.
    @discardableResult
    public func append(frames: Int, sample: (Int, Int) -> Float) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let start = written
        let cap = Int64(capacity)
        for ch in 0..<channelCount {
            storage[ch].withUnsafeMutableBufferPointer { buf in
                var pos = Int(start % cap)
                for f in 0..<frames {
                    buf[pos] = sample(ch, f)
                    pos += 1
                    if pos == capacity { pos = 0 }
                }
            }
        }
        written += Int64(frames)
        return start
    }

    /// Reads absolute frames [start, start + count), clipped to what is still buffered.
    /// Returns nil when nothing in the range is available.
    public func read(from start: Int64, count: Int, channels: [Int]? = nil) -> [[Float]]? {
        lock.lock(); defer { lock.unlock() }
        let oldest = max(0, written - Int64(capacity))
        let s = max(start, oldest)
        let e = min(start + Int64(count), written)
        guard e > s else { return nil }
        let n = Int(e - s)
        let cap = Int64(capacity)
        let chans = channels ?? Array(0..<channelCount)
        return chans.map { ch in
            guard ch >= 0 && ch < channelCount else { return [Float](repeating: 0, count: n) }
            var out = [Float](repeating: 0, count: n)
            var pos = Int(s % cap)
            let src = storage[ch]
            for i in 0..<n {
                out[i] = src[pos]
                pos += 1
                if pos == capacity { pos = 0 }
            }
            return out
        }
    }

    /// Finds the loudest `length`-frame window that ends at or before `end` and starts no earlier
    /// than `end - lookback`, using the average power across `channels`. Returns its start frame.
    public func loudestWindow(endingBefore end: Int64, lookback: Int, length: Int, channels: [Int]? = nil) -> Int64? {
        let end = min(end, totalFrames)
        let start = end - Int64(lookback)
        guard let audio = read(from: start, count: lookback, channels: channels),
              let n = audio.first?.count, n > 0 else { return nil }
        let actualStart = end - Int64(n) // read() only clips the start once end <= totalFrames
        if n <= length { return actualStart }
        var power = [Double](repeating: 0, count: n)
        for ch in audio {
            for i in 0..<n { power[i] += Double(ch[i]) * Double(ch[i]) }
        }
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + power[i] }
        let hop = max(1, length / 8)
        var best = 0
        var bestEnergy = -1.0
        var i = 0
        while i + length <= n {
            let e = prefix[i + length] - prefix[i]
            if e > bestEnergy { bestEnergy = e; best = i }
            i += hop
        }
        return actualStart + Int64(best)
    }
}
