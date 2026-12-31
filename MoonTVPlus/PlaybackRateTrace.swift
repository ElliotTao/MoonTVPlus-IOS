#if DEBUG
import AVFoundation
import KSPlayer
import OSLog
import QuartzCore

/// Sample only around a hold. A new gesture or player invalidates the previous sample.
@MainActor
final class PlaybackRateTrace {
    private let log = Logger(subsystem: "com.elliottao.MoonTVPlus", category: "PlaybackRate")
    private var sequence = 0
    private var backend = ""
    private var sample: Task<Void, Never>?
    private var startedAt: CFTimeInterval?

    func attach(_ player: any MediaPlayerProtocol, filtered: Bool) {
        let previous = backend
        backend = String(describing: type(of: player))
        log.debug("attach previous=\(previous, privacy: .public) backend=\(self.backend, privacy: .public) filtered=\(filtered)")
    }

    func cancelSample() {
        sample?.cancel()
        sample = nil
        startedAt = nil
    }

    // A brief buffering event can start and end between snapshots.
    func loadChanged(_ player: any MediaPlayerProtocol) {
        guard let startedAt else { return }
        let elapsed = (CACurrentMediaTime() - startedAt) * 1000
        let state = "\(player.playbackState)/\(player.loadState)"
        log.debug("#\(self.sequence) state=\(state, privacy: .public) atMs=\(elapsed)")
    }

    func measure(_ player: any MediaPlayerProtocol, down: Bool, target: Float, change: () -> Void) {
        cancelSample()
        sequence += 1
        let label = "#\(sequence) \(backend) \(down ? "press" : "release") target=\(target)"
        let position = player.currentPlaybackTime
        let before = snapshot(player, time: position)
        let start = CACurrentMediaTime()
        startedAt = start
        change()
        let elapsed = (CACurrentMediaTime() - start) * 1000
        let after = snapshot(player, time: player.currentPlaybackTime)
        log.debug("\(label, privacy: .public) before \(before, privacy: .public)")
        log.debug("\(label, privacy: .public) after mainMs=\(elapsed) \(after, privacy: .public)")

        sample = Task { @MainActor [weak self, weak player] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.startedAt = nil
            guard let player else { return }
            let delay = (CACurrentMediaTime() - start) * 1000
            let current = player.currentPlaybackTime
            let settled = self.snapshot(player, time: current, includeAccessLog: true)
            // The output's configured rate can differ from actual playhead progress.
            let observed = (current - position) * 1000 / delay
            self.log.debug("\(label, privacy: .public) followUpMs=\(delay) observedRate=\(observed) \(settled, privacy: .public)")
        }
    }

    private func snapshot(_ player: any MediaPlayerProtocol, time: TimeInterval, includeAccessLog: Bool = false) -> String {
        let ahead = max(0, player.playableTime - time)
        var result = "state=\(player.playbackState) load=\(player.loadState) rate=\(player.playbackRate)"
        result += " position=\(time) bufferSeconds=\(ahead)"
        if let native = (player as? KSAVPlayer)?.player {
            result += " avRate=\(native.rate) control=\(native.timeControlStatus.rawValue)"
            if let reason = native.reasonForWaitingToPlay { result += " waiting=\(reason.rawValue)" }
            if let item = native.currentItem {
                result += " pitch=\(item.audioTimePitchAlgorithm.rawValue)"
                if let clock = item.timebase { result += " clockRate=\(CMTimebaseGetEffectiveRate(clock))" }
                // Defer the access-log copy until after the interactive update.
                if includeAccessLog, let event = item.accessLog()?.events.last {
                    result += " droppedFrames=\(event.numberOfDroppedVideoFrames) stalls=\(event.numberOfStalls)"
                }
            }
        } else if let media = player as? KSMEPlayer {
            result += " audioRate=\(media.audioOutput.playbackRate)"
            if let info = media.dynamicInfo {
                result += " fps=\(info.displayFPS) avDiffMs=\(info.audioVideoSyncDiff * 1000)"
                result += " droppedFrames=\(info.droppedVideoFrameCount) droppedPackets=\(info.droppedVideoPacketCount)"
            }
        }
        return result
    }
}
#endif
