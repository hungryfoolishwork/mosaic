import AVFoundation
import Observation

/// One channel playing live: its player, and the loop that keeps it playing.
///
/// The loop finds what the channel is streaming, plays it, and finds it again before the address expires or
/// after playing fails, waiting longer each time a site turns it away.
@MainActor
@Observable
final class LiveStream {

    enum Status: Equatable {
        case loading
        case playing
        case failed(String)
    }

    let config: StreamConfig
    @ObservationIgnored let player = AVPlayer()

    private(set) var status: Status = .loading

    var isMuted: Bool {
        didSet { player.isMuted = isMuted }
    }

    /// False while nobody can see or hear the stream. It stays loaded but paused.
    private(set) var isActive: Bool

    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var notifications: [any NSObjectProtocol] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var isStopped = false

    /// YouTube's addresses expire after about six hours, so a stream is found again well before that.
    private static let refreshInterval: TimeInterval = 4 * 60 * 60
    private static let maxRetryDelay: TimeInterval = 10 * 60

    /// Starts at the site's own delay and doubles with each failure in a row, so a channel that is offline or
    /// a site that is turning requests away isn't hammered.
    private var retryDelay: TimeInterval {
        let base = config.site.retryDelay
        return min(base * pow(2, Double(max(consecutiveFailures - 1, 0))), Self.maxRetryDelay)
    }

    init(config: StreamConfig, isMuted: Bool = true, isActive: Bool = true) {
        self.config = config
        self.isMuted = isMuted
        self.isActive = isActive
        player.isMuted = isMuted
        player.automaticallyWaitsToMinimizeStalling = true
        load()
    }

    /// Pauses a stream nobody can see or hear, or starts one again. Starting again jumps to what is live now
    /// rather than picking up where it paused.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            if let live = player.currentItem?.seekableTimeRanges.last?.timeRangeValue, live.duration.seconds > 0 {
                player.seek(to: live.end)
            }
            player.play()
        } else {
            player.pause()
        }
    }

    /// Stops playing and looking for the stream, for good. Call before letting go of the stream.
    func stop() {
        isStopped = true
        refreshTask?.cancel()
        refreshTask = nil
        stopObserving()
        player.replaceCurrentItem(with: nil)
    }

    /// Finds the stream again from scratch, as when a channel has just gone live.
    func load() {
        guard !isStopped else { return }
        refreshTask?.cancel()
        status = .loading
        refreshTask = Task { [weak self, config] in
            do {
                let url = try await StreamResolver.resolve(config)
                guard !Task.isCancelled, let self else { return }
                play(url)
                try await Task.sleep(for: .seconds(Self.refreshInterval))
                load()
            } catch is CancellationError {
                // Asked to load again, or stopped. Either way there is nothing left to do here.
            } catch {
                guard !Task.isCancelled, let self else { return }
                failAndRetry((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func play(_ url: URL) {
        stopObserving()

        let item = AVPlayerItem(url: url)
        // Stays close to what is live.
        item.preferredForwardBufferDuration = 2

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor in
                self?.itemStatusChanged(status, message: message)
            }
        }
        let center = NotificationCenter.default
        notifications.append(center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.failAndRetry("Stream ended")
            }
        })
        notifications.append(center.addObserver(
            forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.player.play()
            }
        })

        player.replaceCurrentItem(with: item)
        if isActive {
            player.play()
        }
    }

    private func itemStatusChanged(_ itemStatus: AVPlayerItem.Status, message: String?) {
        switch itemStatus {
        case .readyToPlay:
            status = .playing
            consecutiveFailures = 0
        case .failed:
            failAndRetry(message ?? "Playback failed")
        default:
            break
        }
    }

    private func failAndRetry(_ message: String) {
        guard !isStopped else { return }
        consecutiveFailures += 1
        status = .failed(message)
        let delay = retryDelay
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.load()
        }
    }

    private func stopObserving() {
        statusObservation = nil
        notifications.forEach(NotificationCenter.default.removeObserver)
        notifications.removeAll()
    }
}

/// What the panes showing streams share: which of them has the sound, and when to find every stream again.
@MainActor
@Observable
final class StreamControls {

    /// The pane whose stream is heard. Every other stream is muted, so two never talk over each other. Nil
    /// when all of them are muted.
    var listeningPane: UUID?

    /// Goes up each time every stream should be found again.
    private(set) var reloads = 0

    /// Gives a pane's stream the sound, or mutes it when it already has it.
    func toggleListening(_ pane: UUID) {
        listeningPane = listeningPane == pane ? nil : pane
    }

    /// Finds every stream again, which helps when a channel has just gone live.
    func reload() {
        reloads += 1
    }
}
