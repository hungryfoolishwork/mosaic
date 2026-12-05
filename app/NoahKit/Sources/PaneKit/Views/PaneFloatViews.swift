import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A part of a floating pane's outline that can be dragged to resize the pane.
enum PaneFloatHandle: CaseIterable {
    case top, bottom, leading, trailing
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    /// Which way the handle's edges move with a drag: -1 for the leading or top edge, 1 for the trailing or
    /// bottom edge, and 0 for an axis the handle leaves alone.
    var pull: (x: Int, y: Int) {
        switch self {
        case .top: (0, -1)
        case .bottom: (0, 1)
        case .leading: (-1, 0)
        case .trailing: (1, 0)
        case .topLeading: (-1, -1)
        case .topTrailing: (1, -1)
        case .bottomLeading: (-1, 1)
        case .bottomTrailing: (1, 1)
        }
    }

    var isCorner: Bool { pull.x != 0 && pull.y != 0 }

    var alignment: Alignment {
        switch self {
        case .top: .top
        case .bottom: .bottom
        case .leading: .leading
        case .trailing: .trailing
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }

    /// The frame a drag of this handle makes of `frame`. The edges it moves stop at the edges of `bounds`,
    /// and where the pane would get smaller than a floating pane can be.
    func resizing(_ frame: CGRect, by translation: CGSize, in bounds: CGRect) -> CGRect {
        let minimum = PaneFloat.minimumSize
        var minX = frame.minX, maxX = frame.maxX, minY = frame.minY, maxY = frame.maxY
        switch pull.x {
        case -1: minX = min(max(frame.minX + translation.width, bounds.minX), maxX - minimum.width)
        case 1: maxX = max(min(frame.maxX + translation.width, bounds.maxX), minX + minimum.width)
        default: break
        }
        switch pull.y {
        case -1: minY = min(max(frame.minY + translation.height, bounds.minY), maxY - minimum.height)
        case 1: maxY = max(min(frame.maxY + translation.height, bounds.maxY), minY + minimum.height)
        default: break
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    #if os(macOS)
    var pointerPosition: FrameResizePosition {
        switch self {
        case .top: .top
        case .bottom: .bottom
        case .leading: .leading
        case .trailing: .trailing
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }
    #endif
}

/// Where a floating pane is while it is being dragged or resized.
///
/// The store is told where the pane went when the drag ends. Telling it at every step changes the state
/// everything in the window is drawn from, and the pane then trails the pointer.
///
/// On a Mac a drag by the title bar follows the pointer's own events, which `PanePointerFollower` passes on.
/// A gesture hears of an event at the next display tick, which leaves the pane a frame further behind.
@MainActor
@Observable
final class PaneFloatDrag {
    private var paneID: UUID?
    private var frame: CGRect?
    /// Where the pane was when the drag began.
    @ObservationIgnored private var origin: CGRect?
    /// Where the pane goes for a place of the pointer, while the drag follows the pointer.
    @ObservationIgnored private var place: ((CGPoint) -> CGRect)?
    /// Whether something is passing on the pointer's events.
    @ObservationIgnored var hasPointer = false

    /// Where the drag has taken a pane, or nil when it isn't the one being dragged.
    func frame(of id: UUID) -> CGRect? {
        paneID == id ? frame : nil
    }

    /// Starts a drag of a pane that is at `frame`, unless one is under way. Returns where the pane was when
    /// its drag began.
    func begin(_ id: UUID, at frame: CGRect) -> CGRect {
        if paneID == id, let origin { return origin }
        paneID = id
        origin = frame
        place = nil
        self.frame = frame
        return frame
    }

    func move(to frame: CGRect) {
        guard paneID != nil, self.frame != frame else { return }
        self.frame = frame
    }

    /// Ends the drag of a pane. Returns where it was left, or nil when it wasn't being dragged.
    func end(_ id: UUID) -> CGRect? {
        guard paneID == id else { return nil }
        defer { (paneID, frame, origin, place) = (nil, nil, nil, nil) }
        return frame
    }

    // MARK: Following the pointer

    /// Whether the drag is following the pointer's own events.
    var isFollowingPointer: Bool { place != nil }

    /// Has the drag follow the pointer's own events from here on, when something is passing them on.
    ///
    /// - Parameter place: Where the pane goes for a place of the pointer in the tab's area.
    func followPointer(_ place: @escaping (CGPoint) -> CGRect) {
        guard hasPointer, paneID != nil else { return }
        self.place = place
    }

    /// Moves the pane for a new place of the pointer. Returns whether the pane moved.
    func pointerMoved(to location: CGPoint) -> Bool {
        guard paneID != nil, let frame = place?(location), frame != self.frame else { return false }
        self.frame = frame
        return true
    }

    /// Stops following the pointer, as the button comes up. The drag itself ends when its gesture does.
    func stopFollowingPointer() {
        place = nil
    }
}

extension View {

    /// Passes the pointer's events on to a drag, for a view whose bounds are the tab's area.
    @ViewBuilder
    func followsPointer(for drag: PaneFloatDrag) -> some View {
        #if os(macOS)
        background { PanePointerFollower(drag: drag) }
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Passes the pointer's events on to a drag as they arrive, and has the window drawn again at once.
///
/// SwiftUI hands an event to a gesture at the next display tick and draws then, so what is drawn is up to a
/// frame older than it need be. A pane dragged that way trails the pointer by enough to see.
private struct PanePointerFollower: NSViewRepresentable {
    let drag: PaneFloatDrag

    func makeNSView(context: Context) -> FollowerView {
        FollowerView(drag: drag)
    }

    func updateNSView(_ view: FollowerView, context: Context) {}

    static func dismantleNSView(_ view: FollowerView, coordinator: ()) {
        view.stop()
    }

    final class FollowerView: NSView {
        private let drag: PaneFloatDrag
        private var monitor: Any?
        /// When the window was last drawn from here.
        private var lastDraw: CFTimeInterval = 0

        /// The least time between two draws from here. A mouse can report many times in a frame, and one draw
        /// costs a few milliseconds.
        private static let drawInterval: CFTimeInterval = 0.004

        init(drag: PaneFloatDrag) {
            self.drag = drag
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        // Top left, as in the coordinate space the gestures use.
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                stop()
            } else if monitor == nil {
                let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
                monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                    self?.follow(event) == true ? nil : event
                }
                drag.hasPointer = true
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            drag.hasPointer = false
            drag.stopFollowingPointer()
        }

        /// Moves the pane for an event of the drag being followed. Returns whether the event is used up.
        ///
        /// A step of the drag stops here. The gesture that began the drag has no use for it, and handing it
        /// on costs as much again as moving the pane does. The button coming up goes on, to end the gesture.
        private func follow(_ event: NSEvent) -> Bool {
            guard drag.isFollowingPointer else { return false }
            // A press can't be part of the drag that was being followed, so that one ended without a word.
            guard event.type != .leftMouseDown, let window, event.window === window else {
                drag.stopFollowingPointer()
                return false
            }
            let moved = drag.pointerMoved(to: convert(event.locationInWindow, from: nil))
            let isLast = event.type == .leftMouseUp
            if isLast { drag.stopFollowingPointer() }

            let now = CACurrentMediaTime()
            if moved, isLast || now - lastDraw >= Self.drawInterval {
                lastDraw = now
                // Laid out and sent to the screen now. Left alone, both wait for the next display tick.
                window.layoutIfNeeded()
                CATransaction.flush()
            }
            return !isLast
        }
    }
}
#endif

/// Invisible handles along a floating pane's edges and at its corners. Dragging one resizes the pane.
struct PaneFloatResizer: View {
    /// Where the pane is, in the tab's area.
    let frame: CGRect
    /// The tab's area, which the pane stays inside.
    let bounds: CGRect
    let resize: (CGRect) -> Void
    let onEnded: () -> Void

    /// The pane's frame when the drag began.
    @State private var origin: CGRect?

    var body: some View {
        let grip = PaneMetrics.floatGrip

        ZStack {
            ForEach(PaneFloatHandle.allCases, id: \.self) { handle in
                let pull = handle.pull
                Color.clear
                    .contentShape(Rectangle())
                    // An edge's handle runs between the corners. A corner's reaches a little along both edges.
                    .frame(
                        width: handle.isCorner ? grip * 4 : pull.x != 0 ? grip * 2 : nil,
                        height: handle.isCorner ? grip * 4 : pull.y != 0 ? grip * 2 : nil
                    )
                    .padding(.horizontal, !handle.isCorner && pull.x == 0 ? grip * 4 : 0)
                    .padding(.vertical, !handle.isCorner && pull.y == 0 ? grip * 4 : 0)
                    #if os(macOS)
                    .pointerStyle(.frameResize(position: handle.pointerPosition))
                    #endif
                    .gesture(
                        // Measured in the window, since the pane moves under the pointer as its edge does.
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let origin = origin ?? frame
                                self.origin = origin
                                resize(handle.resizing(origin, by: value.translation, in: bounds))
                            }
                            .onEnded { _ in
                                origin = nil
                                onEnded()
                            }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: handle.alignment)
            }
        }
        // The handles straddle the pane's outline.
        .padding(-grip)
        .accessibilityHidden(true)
    }
}

/// The minimized panes of a tab, as a row of chips at the trailing end below its panes. Clicking a chip brings
/// its pane back to where it was floating.
struct PaneMinimizedBar<Route: PaneRoute>: View {
    let panes: [Pane<Route>]
    /// The coordinate space the chips' frames are reported in.
    let space: String
    let description: (Pane<Route>) -> PaneDescription<Route>
    let restore: (UUID) -> Void
    let close: (UUID) -> Void
    /// Told where each pane's chip is, for the pane to shrink into.
    let onFrameChange: (UUID, CGRect) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                PaneChipRow(width: proxy.size.width) {
                    ForEach(panes) { pane in
                        PaneChip(description: description(pane)) {
                            restore(pane.id)
                        } close: {
                            close(pane.id)
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frame in
                            onFrameChange(pane.id, frame)
                        }
                        .transition(.paneChip(reduceMotion: reduceMotion))
                    }
                }
                // Room for the chips' hairline outlines, which the scroll view would otherwise clip.
                .padding(.vertical, 1)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)
            .padding(.vertical, -1)
        }
        .frame(height: PaneMetrics.chipHeight)
    }
}

extension AnyTransition {

    /// How a chip comes and goes. Its pane turns into it, so the chip shows once the pane has got there, and
    /// goes the moment the pane sets off again. With less motion asked for, the pane fades and so does the chip.
    static func paneChip(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let arrival = Animation.linear(duration: 0.05).delay(PaneMetrics.minimizeDuration)
        return .asymmetric(insertion: .opacity.animation(arrival), removal: .identity)
    }
}

/// A minimized pane: its icon and title, and a close button that shows while the pointer is over the chip.
struct PaneChip<Route: PaneRoute>: View {
    let description: PaneDescription<Route>
    let restore: () -> Void
    let close: () -> Void

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.paneRadius)

        HStack(spacing: 12) {
            Button(action: restore) {
                HStack(spacing: 4) {
                    if let icon = description.icon {
                        PaneIconView(icon)
                    }
                    Text(description.title)
                        .foregroundStyle(Color.paneLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show \(description.title)")
            .accessibilityLabel("Show \(description.title)")

            PaneGlyphButton(symbol: "xmark", help: "Close Pane", action: close)
                .opacity(showsClose ? 1 : 0)
        }
        .font(.pane)
        .padding(.horizontal, 8)
        .frame(height: PaneMetrics.chipHeight)
        .paneSurface(shape, outline: .faint)
        .contentShape(shape)
        .onHover { isHovered = $0 }
    }

    /// Without a pointer there is no hovering, so the button always shows.
    private var showsClose: Bool {
        #if os(macOS)
        isHovered
        #else
        true
        #endif
    }
}

/// Lays chips out in a row against the trailing edge. Each is as wide as its title up to a limit. When the
/// row runs out of room the widest give way first, down to a minimum, and after that the row is wider than
/// the space it was given, for a scroll view to scroll.
struct PaneChipRow: Layout {
    /// The room there is for the row.
    var width: CGFloat
    var spacing: CGFloat = PaneMetrics.gutter

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = Self.widths(ideal: ideals(of: subviews), in: width, spacing: spacing)
        let total = widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0))
        return CGSize(width: max(width, total), height: PaneMetrics.chipHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = Self.widths(ideal: ideals(of: subviews), in: width, spacing: spacing)
        var x = bounds.maxX
        for (subview, width) in zip(subviews, widths).reversed() {
            x -= width
            subview.place(
                at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x -= spacing
        }
    }

    private func ideals(of subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.unspecified).width }
    }

    /// The width of each chip, given the widths they would like.
    static func widths(ideal: [CGFloat], in available: CGFloat, spacing: CGFloat) -> [CGFloat] {
        let limits = PaneMetrics.chipWidths
        let widths = ideal.map { min(max($0.rounded(.up), limits.lowerBound), limits.upperBound) }
        let room = available - spacing * CGFloat(max(widths.count - 1, 0))
        guard widths.reduce(0, +) > room else { return widths }

        // Narrower chips keep their width. The rest share what is left equally.
        var remaining = room
        var cap = limits.lowerBound
        let sorted = widths.sorted()
        for (index, width) in sorted.enumerated() {
            let count = CGFloat(sorted.count - index)
            if width * count <= remaining {
                remaining -= width
            } else {
                cap = max((remaining / count).rounded(.down), limits.lowerBound)
                break
            }
        }
        return widths.map { min($0, cap) }
    }
}
