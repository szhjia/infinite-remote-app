import AudioToolbox
import CoreAudio
@preconcurrency import CoreBluetooth
import Foundation
import os

extension RemoteMicrophone {
    struct Requirements {
        var bluetoothAuthorized: @MainActor () -> Bool
        var loopbackAvailable: @MainActor () -> Bool

        static var system: Self {
            Self(
                bluetoothAuthorized: { RemoteMicrophone.isBluetoothAuthorized },
                loopbackAvailable: { BlackHoleDevice.currentID() != nil }
            )
        }
    }

    static var isBluetoothAuthorized: Bool {
        CBCentralManager.authorization == .allowedAlways
    }
}

enum BlackHoleDevice {
    static let uid = "BlackHole2ch_UID"

    static func currentID() -> AudioDeviceID? {
        let deviceUID = uid as CFString
        var qualifier = Unmanaged.passUnretained(deviceUID).toOpaque()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout.size(ofValue: qualifier)),
            &qualifier,
            &size,
            &device
        )
        guard result == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }
}

/// Sends mono PCM to the specific loopback device without changing system defaults.
@MainActor
final class LoopbackOutput {
    private struct BufferState {
        var pending: [Int16] = []
        var queuedByBuffer: [AudioQueueBufferRef: Int] = [:]
        var completedSamples = 0
        var stopped = false
        var enqueueFailed = false
    }

    private typealias BufferPool = OSAllocatedUnfairLock<BufferState>

    private final class Playback {
        let queue: AudioQueueRef
        let device: AudioDeviceID
        let buffers: BufferPool
        var initialBuffers: [AudioQueueBufferRef] = []
        var started = false

        init(queue: AudioQueueRef, device: AudioDeviceID, buffers: BufferPool) {
            self.queue = queue
            self.device = device
            self.buffers = buffers
        }

        deinit {
            buffers.withLockUnchecked { $0.stopped = true }
            AudioQueueDispose(queue, true)
        }
    }

    private var playback: Playback?
    private nonisolated static let bufferSamples = 320 // 20 ms at 16 kHz
    private static let maximumPendingSamples = 8000
    private static let bufferCallbacks = DispatchQueue(label: "com.xahacktech.infinite-remote.loopback-buffers")

    var completedSamples: Int {
        playback?.buffers.withLockUnchecked { $0.completedSamples } ?? 0
    }

    func start() -> Bool {
        stop()
        guard let device = BlackHoleDevice.currentID() else { return false }
        var format = AudioStreamBasicDescription(
            mSampleRate: 16000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger |
                kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let pool = BufferPool(uncheckedState: BufferState())
        var created: AudioQueueRef?
        // AudioQueueDispose can wait for buffer callbacks. Let them run even
        // when the main actor is closing the stream.
        let returnBuffer: @Sendable (AudioQueueRef, AudioQueueBufferRef) -> Void = { queue, buffer in
            pool.withLockUnchecked {
                $0.completedSamples += $0.queuedByBuffer.removeValue(forKey: buffer) ?? 0
            }
            Self.enqueue(buffer, on: queue, from: pool)
        }
        let result = AudioQueueNewOutputWithDispatchQueue(&created, &format, 0, Self.bufferCallbacks, returnBuffer)
        guard result == noErr, let queue = created else { return false }
        let session = Playback(queue: queue, device: device, buffers: pool)
        // Bind this queue before starting it so AVAudioEngine graph changes
        // and changes to the system's default output do not reroute the mic.
        let deviceUID = BlackHoleDevice.uid as CFString
        var uid = Unmanaged.passUnretained(deviceUID)
        let bindResult = withExtendedLifetime(deviceUID) {
            AudioQueueSetProperty(
                queue,
                kAudioQueueProperty_CurrentDevice,
                &uid,
                UInt32(MemoryLayout.size(ofValue: uid))
            )
        }
        guard bindResult == noErr else { return false }
        let bytes = UInt32(Self.bufferSamples * MemoryLayout<Int16>.stride)
        for _ in 0 ..< 3 {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(queue, bytes, &buffer) == noErr, let buffer else { return false }
            session.initialBuffers.append(buffer)
        }
        playback = session
        return true
    }

    func write(_ pcm: [Int16]) -> Bool {
        guard let playback, BlackHoleDevice.currentID() == playback.device else { return false }
        let accepted = playback.buffers.withLockUnchecked { state in
            guard !state.enqueueFailed,
                  state.pending.count + pcm.count <= Self.maximumPendingSamples else { return false }
            state.pending.append(contentsOf: pcm)
            return true
        }
        guard accepted else { return false }
        if !playback.started {
            for buffer in playback.initialBuffers {
                guard Self.enqueue(buffer, on: playback.queue, from: playback.buffers) else { return false }
            }
            playback.initialBuffers.removeAll()
            guard AudioQueueStart(playback.queue, nil) == noErr else { return false }
            playback.started = true
        }
        return true
    }

    @discardableResult
    private nonisolated static func enqueue(
        _ buffer: AudioQueueBufferRef,
        on queue: AudioQueueRef,
        from pool: BufferPool
    ) -> Bool {
        let shouldEnqueue = pool.withLockUnchecked { state in
            guard !state.stopped, !state.enqueueFailed else { return false }
            let count = min(state.pending.count, bufferSamples)
            let sampleBytes = MemoryLayout<Int16>.stride
            let destination = UnsafeMutableRawBufferPointer(
                start: buffer.pointee.mAudioData,
                count: bufferSamples * sampleBytes
            )
            // Keep the queue fed when BLE packets arrive late. An empty playback
            // queue can stay silent even after it accepts the next real buffer.
            destination.initializeMemory(as: UInt8.self, repeating: 0)
            if count > 0 {
                state.pending.withUnsafeBytes { source in
                    if let address = source.baseAddress {
                        buffer.pointee.mAudioData.copyMemory(from: address, byteCount: count * sampleBytes)
                    }
                }
            }
            state.pending.removeFirst(count)
            state.queuedByBuffer[buffer] = count
            buffer.pointee.mAudioDataByteSize = UInt32(destination.count)
            return true
        }
        guard shouldEnqueue else { return false }
        guard AudioQueueEnqueueBuffer(queue, buffer, 0, nil) == noErr else {
            pool.withLockUnchecked { $0.enqueueFailed = true }
            return false
        }
        return true
    }

    func stop() {
        playback = nil
    }
}
