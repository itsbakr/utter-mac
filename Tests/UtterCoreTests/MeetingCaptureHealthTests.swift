import AudioToolbox
import CoreAudio
import Foundation
import Testing
@testable import UtterCore

/// The capture health that needs no hardware (SPEC 14.6 and 14.7): the mic watch, the recorder's life, the activity
/// that keeps the Mac awake, and the hand-off ring's size, overflow and drain.
@Suite struct MeetingCaptureHealthTests {
    static let second: UInt64 = 1_000_000_000

    // MARK: Mic watch

    /// Observes the watch and says whether its problem changed.
    static func look(_ watch: inout MeetingMicWatch, allowed: Bool = true, running: Bool = true, muted: Bool = false,
                     at seconds: UInt64) -> Bool {
        watch.observe(allowed: allowed, running: running, muted: muted, at: seconds * second)
    }

    @Test func noMicrophoneAccessIsAProblemAtOnce() {
        var watch = MeetingMicWatch()
        let changed = Self.look(&watch, allowed: false, running: false, at: 0)
        #expect(changed && watch.problem == .notAllowed && watch.quietSince == nil)
        let again = Self.look(&watch, allowed: false, running: false, at: 1)
        #expect(!again)
    }

    @Test func aMicThatHasNotRunForTenSecondsIsAProblem() {
        var watch = MeetingMicWatch()
        let changes = [0, 9, 10].map { Self.look(&watch, running: false, at: $0) }
        #expect(changes == [false, false, true] && watch.problem == .notRunning)
        let back = Self.look(&watch, at: 11)
        #expect(back && watch.problem == nil)
    }

    @Test func sixtySecondsOfExactZerosWhileNotMutedIsAProblem() {
        var watch = MeetingMicWatch()
        _ = Self.look(&watch, at: 0)
        #expect(watch.quietSince == 0)
        watch.heard(at: 30 * Self.second)
        let changes = [89, 90].map { Self.look(&watch, at: $0) }
        #expect(changes == [false, true] && watch.problem == .silent && watch.quietSince == 30 * Self.second)
        // Sound again: the problem goes at the next look.
        watch.heard(at: 95 * Self.second)
        let cleared = Self.look(&watch, at: 96)
        #expect(cleared && watch.problem == nil)
    }

    @Test func muteAndPauseAreNotSilence() {
        var watch = MeetingMicWatch()
        let muted = [0, 120].map { Self.look(&watch, muted: true, at: $0) }
        #expect(muted == [false, false] && watch.problem == nil && watch.quietSince == nil)
        // Unmuted at 120 s, the zeros count from there.
        let unmuted = [120, 179, 180].map { Self.look(&watch, at: $0) }
        #expect(unmuted == [false, false, true] && watch.problem == .silent)
        watch.pause()
        #expect(watch.problem == nil && watch.quietSince == nil)
        _ = Self.look(&watch, at: 500)
        #expect(watch.problem == nil && watch.quietSince == 500 * Self.second)
        // A mic that stops and starts again counts its zeros afresh.
        _ = Self.look(&watch, running: false, at: 550)
        _ = Self.look(&watch, at: 551)
        let afresh = Self.look(&watch, at: 600)
        #expect(!afresh && watch.problem == nil && watch.quietSince == 551 * Self.second)
    }

    // MARK: Start

    /// R7: a second start, or one after the stop, throws instead of passing for a recording that runs.
    @Test func onlyAnIdleRecorderStarts() throws {
        #expect(try MeetingCapturePhase.idle.started() == .recording)
        for phase in [MeetingCapturePhase.recording, .paused, .stopped] {
            #expect(throws: MeetingCaptureStartError.notIdle) { try phase.started() }
        }
        #expect(MeetingCapturePhase.recording.isLive && MeetingCapturePhase.paused.isLive)
        #expect(!MeetingCapturePhase.idle.isLive && !MeetingCapturePhase.stopped.isLive)
    }

    // MARK: Activity

    final class Activities {
        var begun: [String] = []
        var ended: [ObjectIdentifier] = []
        let token = NSObject()

        func hold() -> MeetingRecordingActivity {
            MeetingRecordingActivity(begin: { reason in
                self.begun.append(reason)
                return self.token
            }, end: { token in
                self.ended.append(ObjectIdentifier(token))
            })
        }
    }

    /// RM2: the activity is held from the start and ended exactly once, whichever way the recording ends.
    @Test func theActivityIsHeldUntilTheRecordingEndsAndEndedOnce() {
        let activities = Activities()
        let activity = activities.hold()
        #expect(activities.begun == [MeetingRecordingActivity.reason] && activity.isHeld)
        activity.end()
        activity.end()
        #expect(activities.ended == [ObjectIdentifier(activities.token)] && !activity.isHeld)
    }

    @Test func anActivityNeverEndedEndsWhenItGoesAway() {
        let activities = Activities()
        do {
            _ = activities.hold()
        }
        #expect(activities.ended.count == 1)
    }

    // MARK: Ring

    /// Writes mono samples into the ring as an IO thread would.
    static func write(_ ring: MonoRing, _ samples: [Float], hostTime: UInt64) {
        var data = samples
        data.withUnsafeMutableBytes { raw in
            let list = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(list.unsafeMutablePointer) }
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            ring.write(list, range: 0..<1, frames: samples.count, channelsPerBuffer: 1, hostTime: hostTime)
        }
    }

    /// R4: the queue can stall 10 s before a ring loses anything.
    @Test func aRingHoldsTenSecondsAtItsRate() {
        #expect(CaptureRules.ringSeconds == 10)
        #expect(MonoRing(sampleRate: 48_000).capacity == 480_000 && MonoRing(sampleRate: 16_000).capacity == 160_000)
    }

    /// RM3: the first drain makes room for the whole ring before it takes the lock, so a later drain of a full ring
    /// copies into the same storage and never allocates while the IO side waits.
    @Test func theFirstDrainMakesRoomForTheWholeRing() {
        let ring = MonoRing(sampleRate: 1_000)
        var out: [Float] = []
        Self.write(ring, [Float](repeating: 0.25, count: 100), hostTime: 1_000)
        #expect(ring.drain(into: &out).count == 100)
        #expect(out.capacity >= ring.capacity)
        let storage = out.withUnsafeBufferPointer { $0.baseAddress }
        Self.write(ring, [Float](repeating: 0.5, count: ring.capacity), hostTime: 2_000)
        let batch = ring.drain(into: &out)
        #expect(batch.count == ring.capacity && batch.dropped == 0 && out.count == ring.capacity)
        #expect(out.withUnsafeBufferPointer { $0.baseAddress } == storage)
    }

    @Test func aFullRingDropsTheOldestAndMovesItsHostTimeOn() {
        let ring = MonoRing(sampleRate: 1_000)
        // Twelve seconds while the queue stalls: the first two are overwritten.
        for index in 0..<12 {
            let host = AudioConvertNanosToHostTime(5 * Self.second + UInt64(index) * Self.second)
            Self.write(ring, [Float](repeating: Float(index + 1) / 100, count: 1_000), hostTime: host)
        }
        var out: [Float] = []
        let batch = ring.drain(into: &out)
        #expect(batch.count == 10_000 && batch.dropped == 2_000)
        #expect(out.first == 0.03 && out.last == 0.12)
        let movedOn = Int64(AudioConvertHostTimeToNanos(batch.hostTime)) - Int64(5 * Self.second)
        #expect(abs(movedOn - Int64(2 * Self.second)) < 1_000)
        #expect(CaptureRules.isDropout(droppedSamples: batch.dropped, sampleRate: ring.sampleRate))
    }

    @Test func theDrainTellsExactSilenceFromQuietSound() {
        let ring = MonoRing(sampleRate: 1_000)
        var out: [Float] = []
        Self.write(ring, [Float](repeating: 0, count: 50), hostTime: 1)
        #expect(ring.drain(into: &out).peak == 0)
        Self.write(ring, [0, -0.000_1, 0], hostTime: 2)
        #expect(ring.drain(into: &out).peak > 0)
        #expect(ring.drain(into: &out) == MonoRing.Batch())
    }
}
