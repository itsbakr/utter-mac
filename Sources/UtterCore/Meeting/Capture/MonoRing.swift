import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Hand-off from a real-time IO thread (the tap's IOProc, the mic's sink) to `utter.meeting.audio`: a preallocated
/// mono Float ring of `CaptureRules.ringSeconds` (10 s) at the source's rate, the same pattern as dictation's
/// `InputRing` (NOTETAKER.md 2.1, SPEC 14.6).
///
/// The writer averages channels into the ring and remembers the host time (mach ticks) of the oldest unread sample
/// and the loudest sample since the last drain, so the drained batch can be placed on the meeting timeline and the
/// zero watchdog can tell exact digital silence (a peak of exactly 0) from quiet sound. If the queue falls a full
/// ring behind (stalled 10 s), the oldest audio is overwritten and the batch's host time moves on by what was lost.
/// The Mutex is an uncontended unfair lock held for a copy on either side: the IO side never allocates, logs or
/// blocks for long, and a drain reserves room for the whole ring before it takes the lock, so it never allocates
/// while the IO side waits.
public final class MonoRing: @unchecked Sendable {
    /// What one drain moved out.
    public struct Batch: Sendable, Equatable {
        /// Host time (mach ticks) of the first drained sample; 0 when nothing was drained.
        public var hostTime: UInt64 = 0
        public var count = 0
        /// Samples overwritten because the queue fell a full ring behind.
        public var dropped = 0
        /// Loudest absolute sample; exactly 0 means digital silence.
        public var peak: Float = 0
    }

    public let sampleRate: Double
    public let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private let state = Mutex(Cursor())

    private struct Cursor {
        var start = 0
        var count = 0
        var dropped = 0
        var firstHostTime: UInt64 = 0
        var peak: Float = 0
    }

    public init(sampleRate: Double, seconds: Double = CaptureRules.ringSeconds) {
        self.sampleRate = sampleRate
        capacity = max(1, Int(sampleRate * seconds))
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit { storage.deallocate() }

    /// IO thread. Averages `frames` frames from `buffers[range]`: one interleaved buffer of `channelsPerBuffer`
    /// channels, or several mono planes (`channelsPerBuffer` 1). Buffers too small for `frames` are ignored whole.
    public func write(_ buffers: UnsafeMutableAudioBufferListPointer, range: Range<Int>, frames: Int,
                      channelsPerBuffer: Int, hostTime: UInt64) {
        guard frames > 0, channelsPerBuffer > 0, !range.isEmpty, range.lowerBound >= 0,
              range.upperBound <= buffers.count else { return }
        let needed = frames * channelsPerBuffer * MemoryLayout<Float>.size
        for index in range {
            guard buffers[index].mData != nil, Int(buffers[index].mDataByteSize) >= needed else { return }
        }
        let planes = range.count
        let scale = 1 / Float(planes * channelsPerBuffer)
        let capacity = capacity
        let storage = storage
        state.withLock { cursor in
            if cursor.count == 0 { cursor.firstHostTime = hostTime }
            for frame in 0..<frames {
                var sum: Float = 0
                for index in range {
                    guard let data = buffers[index].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let base = frame * channelsPerBuffer
                    for channel in 0..<channelsPerBuffer { sum += data[base + channel] }
                }
                let sample = sum * scale
                cursor.peak = max(cursor.peak, abs(sample))
                storage[(cursor.start + cursor.count) % capacity] = sample
                if cursor.count < capacity {
                    cursor.count += 1
                } else {
                    cursor.start = (cursor.start + 1) % capacity
                    cursor.dropped += 1
                }
            }
        }
    }

    /// Recorder queue: moves everything buffered into `out` (replacing its contents). `out` gets room for the whole
    /// ring first, outside the lock, so the copy under the lock never allocates; keep passing the same array.
    public func drain(into out: inout [Float]) -> Batch {
        out.removeAll(keepingCapacity: true)
        if out.capacity < capacity { out.reserveCapacity(capacity) }
        let rate = sampleRate
        let capacity = capacity
        let storage = storage
        return state.withLock { cursor in
            guard cursor.count > 0 else {
                let dropped = cursor.dropped
                cursor = Cursor()
                return Batch(dropped: dropped)
            }
            let head = min(cursor.count, capacity - cursor.start)
            out.append(contentsOf: UnsafeBufferPointer(start: storage + cursor.start, count: head))
            if head < cursor.count {
                out.append(contentsOf: UnsafeBufferPointer(start: storage, count: cursor.count - head))
            }
            // Overwritten samples moved the oldest unread sample later in time.
            var first = cursor.firstHostTime
            if cursor.dropped > 0 {
                first &+= AudioConvertNanosToHostTime(UInt64(Double(cursor.dropped) / rate * 1_000_000_000))
            }
            let batch = Batch(hostTime: first, count: cursor.count, dropped: cursor.dropped, peak: cursor.peak)
            cursor = Cursor()
            return batch
        }
    }

    /// Drops everything buffered.
    public func reset() { state.withLock { $0 = Cursor() } }
}
