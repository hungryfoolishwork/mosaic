import SwiftUI
import PaneKit

/// Plays a stream package: a live video feed that fills the pane, with a button to hear it.
///
/// One stream has the sound at a time. A stream that can't be seen is paused, unless it is the one being
/// listened to.
struct StreamViewer: FileViewer {
    let id = "stream"
    let name = "Stream"
    let symbol = "dot.radiowaves.left.and.right"
    let keywords = ["live", "video", "channel"]

    var paneStyle: FilePaneStyle { .screen }

    func fit(for file: FileInfo) -> FileViewerFit? {
        file.type == .stream ? .natural : nil
    }

    func view(for file: OpenFile) -> some View {
        StreamFileView(file: file)
    }

    func commands(in state: AppState) -> [PaneCommand] {
        guard let pane = state.panes.focusedPane?.id else { return [] }
        let isListening = state.streams.listeningPane == pane
        return [
            PaneCommand(
                id: "stream.listen", title: Self.listenTitle(isListening),
                icon: .symbol(Self.listenSymbol(isListening)), keywords: ["sound", "audio", "volume", "unmute"]
            ) {
                state.streams.toggleListening(pane)
            },
            PaneCommand(
                id: "stream.reload", title: "Reload Streams", icon: .symbol("arrow.clockwise"),
                keywords: ["refresh", "live"]
            ) {
                state.streams.reload()
            },
        ]
    }

    @ViewBuilder
    func menuItems(in state: AppState) -> some View {
        if let pane = state.panes.focusedPane?.id {
            Button(Self.listenTitle(state.streams.listeningPane == pane)) {
                state.streams.toggleListening(pane)
            }
        }
        Button("Reload Streams") { state.streams.reload() }
    }

    static func listenTitle(_ isListening: Bool) -> String {
        isListening ? "Mute Stream" : "Listen to Stream"
    }

    /// The speaker says what the stream is doing now, not what pressing it would do.
    static func listenSymbol(_ isListening: Bool) -> String {
        isListening ? "speaker.wave.2" : "speaker.slash"
    }
}

/// Reads a stream package's config, then plays what it names.
private struct StreamFileView: View {
    let file: OpenFile

    var body: some View {
        FileLoader(file: file, load: { await StreamConfig.load($0) }) { loaded in
            switch loaded {
            case .success(let config):
                StreamView(config: config, pane: file.pane)
            case .failure(let problem):
                ContentUnavailableView(
                    "Can’t Play This Stream", systemImage: "play.slash", description: Text(problem.reason)
                )
            }
        }
    }
}

private struct StreamView: View {
    let config: StreamConfig
    let pane: PaneContext<Route>

    @Environment(AppState.self) private var state
    @State private var stream: LiveStream?

    private var isListening: Bool {
        state.streams.listeningPane == pane.paneID
    }

    /// A stream nobody can see or hear has no reason to play.
    private var isWanted: Bool {
        pane.isVisible || isListening
    }

    var body: some View {
        ZStack {
            Color.black
            if let stream {
                StreamPicture(player: stream.player)
                StreamStatus(status: stream.status)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Button(StreamViewer.listenTitle(isListening), systemImage: StreamViewer.listenSymbol(isListening)) {
                state.streams.toggleListening(pane.paneID)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(StreamButtonStyle())
            .help(isListening ? "Mute" : "Listen to \(config.name ?? config.channel)")
            .padding(16)
        }
        // A config that changes on disk is a different stream.
        .task(id: config) {
            stream?.stop()
            let stream = LiveStream(config: config, isMuted: !isListening, isActive: isWanted)
            stream.player.preventsDisplaySleepDuringVideoPlayback = pane.isVisible
            self.stream = stream
        }
        .onChange(of: isListening) {
            stream?.isMuted = !isListening
        }
        .onChange(of: isWanted) {
            stream?.setActive(isWanted)
        }
        .onChange(of: pane.isVisible) {
            // A stream that is only heard needn't keep the display awake.
            stream?.player.preventsDisplaySleepDuringVideoPlayback = pane.isVisible
        }
        .onChange(of: state.streams.reloads) {
            stream?.load()
        }
        .onDisappear {
            stream?.stop()
            stream = nil
            // The sound goes with the stream, so the next stream in this pane starts out muted.
            if isListening {
                state.streams.listeningPane = nil
            }
        }
    }
}

/// What a stream says while there is no picture.
private struct StreamStatus: View {
    let status: LiveStream.Status

    var body: some View {
        switch status {
        case .loading:
            ProgressView()
                .controlSize(.large)
        case .failed(let message):
            VStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title)
                Text(message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                Text("Retrying…")
                    .font(.caption)
                    .opacity(0.6)
            }
            .padding(24)
            .foregroundStyle(.white)
            // A stream that stopped leaves its last frame up, which the message has to read over.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.6))
        case .playing:
            EmptyView()
        }
    }
}

/// The capsules over a stream's picture. They have to read over anything from a black screen to a white one,
/// so there is a dark layer under the light one.
private struct StreamButtonStyle: ButtonStyle {

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .frame(minWidth: 18, minHeight: 14)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background {
                Capsule()
                    .fill(.black.opacity(0.35))
                    .overlay(Capsule().fill(.white.opacity(configuration.isPressed ? 0.35 : 0.2)))
            }
            .contentShape(Capsule())
    }
}
