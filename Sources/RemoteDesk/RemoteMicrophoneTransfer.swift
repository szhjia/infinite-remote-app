import Foundation
import OSLog
import RemoteCore

/// Buffers one ATVV stream until enough decoded samples are ready for the loopback device.
@MainActor
final class RemoteMicrophoneTransfer {
    enum Delivery { case empty, forwarded, failed }

    private let frameLength: Int
    private let logger: Logger
    private var decoder = ATVVAudio()
    private var encoded = Data()
    private var pcm: [Int16] = []
    private let started = ContinuousClock.now
    private var packets = 0
    private var lastPacket: Duration = .zero
    private var queuedSamples = 0
    private var lastSignal: Duration?
    private var discardedBytes = 0

    init(frameLength: Int, logger: Logger) {
        self.frameLength = frameLength
        self.logger = logger
    }

    var hasBatch: Bool {
        pcm.count >= 960
    }

    func synchronize(_ bytes: [UInt8]) {
        if decoder.sync(bytes) {
            discardedBytes += encoded.count
            encoded.removeAll(keepingCapacity: true)
        }
    }

    func append(_ data: Data) {
        packets += 1
        lastPacket = started.duration(to: .now)
        encoded.append(data)
        while encoded.count >= frameLength {
            pcm += decoder.decode(encoded.prefix(frameLength))
            encoded.removeFirst(frameLength)
        }
    }

    func flush(to output: LoopbackOutput?) -> Delivery {
        guard !pcm.isEmpty else { return .empty }
        defer { pcm.removeAll(keepingCapacity: true) }
        guard output?.write(pcm) == true else { return .failed }
        queuedSamples += pcm.count
        if pcm.contains(where: { abs(Int($0)) >= 32 }) {
            let firstSignal = lastSignal == nil
            lastSignal = started.duration(to: .now)
            if firstSignal {
                logger.notice("Non-silent PCM from the remote was forwarded to BlackHole")
            }
        }
        return .forwarded
    }

    func logEnd(_ reason: String, keyHeld: @escaping () -> Bool, returnedSamples: Int) {
        let elapsed = String(describing: started.duration(to: .now))
        let packetTime = String(describing: lastPacket)
        let signalTime = lastSignal.map { String(describing: $0) } ?? "none"
        logger.notice("""
        ATVV transfer ended (\(reason, privacy: .public)): elapsed=\(elapsed, privacy: .public) \
        keyHeld=\(keyHeld(), privacy: .public) packets=\(self.packets, privacy: .public) \
        lastPacket=\(packetTime, privacy: .public) lastSignal=\(signalTime, privacy: .public) \
        queuedSamples=\(self.queuedSamples, privacy: .public) returnedSamples=\(returnedSamples, privacy: .public) \
        syncDiscardedBytes=\(self.discardedBytes, privacy: .public)
        """)
    }
}
