import SwiftUI

/// What a pane's content view is given: where it is, and ways to navigate from there.
@MainActor
public struct PaneContext<Route: PaneRoute> {
    public let store: PaneStore<Route>
    public let paneID: UUID
    public let tabID: UUID
    /// The route the pane is showing.
    public let route: Route
    /// Whether this is the focused pane of the selected tab.
    public let isFocused: Bool
    /// Whether the pane can be seen: its tab is the selected one, and the pane isn't minimized or behind an
    /// expanded one. Content that plays, such as a film, can stop while it can't be.
    public let isVisible: Bool

    /// Navigates this pane to `route`, adding to its history.
    public func navigate(to route: Route) {
        store.open(route, in: .focusedPane, from: paneID)
    }

    /// Opens `route` somewhere else: a new tab, or a split beside this pane.
    public func open(_ route: Route, in target: PaneOpenTarget) {
        store.open(route, in: target, from: paneID)
    }

    public func close() {
        store.closePane(paneID)
    }
}

/// Lays out one tab's panes and the dividers between them. Floating panes are drawn over the split, and
/// minimized ones are a row of chips below it.
///
/// Panes are positioned from computed frames rather than nested stacks, so a pane keeps its view identity,
/// and with it its scroll position and other state, when the layout around it changes. That goes for a pane
/// that starts to float or is minimized too.
struct PaneSplitView<Route: PaneRoute, Content: View>: View {
    let store: PaneStore<Route>
    let tab: PaneTab<Route>
    /// Whether this is the selected tab. Other tabs stay alive but hidden.
    let isActive: Bool
    /// Whether the top bar is hidden, leaving this tab's panes to stand in for the window's title bar.
    let holdsWindowControls: Bool
    /// What the palette in an empty pane can run.
    let commands: [PaneCommandSection]
    let describe: (Route) -> PaneDescription<Route>
    let content: (PaneContext<Route>) -> Content

    /// The leading share of the divider being dragged, as it was when the drag began.
    @State private var dragOrigin: Double?
    /// The pane being dragged to a new place, and where the pointer has taken it.
    @GestureState private var move: PaneMove?
    /// The floating pane being dragged or resized, and where the pointer has taken it.
    @State private var floatDrag = PaneFloatDrag()
    /// Where the chip of each minimized pane is, in the tab's area. A pane shrinks into its chip.
    @State private var chipFrames: [UUID: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The coordinate space of the panes and the chips below them. Its origin is the origin of the tab's area.
    private static var space: String { "PaneSplitView.chips" }

    var body: some View {
        let minimized = tab.minimizedPanes

        VStack(spacing: PaneMetrics.gutter) {
            panes
            if !minimized.isEmpty {
                PaneMinimizedBar(panes: minimized, space: Self.space, description: description) { id in
                    store.restore(id)
                } close: { id in
                    store.closePane(id)
                } onFrameChange: { id, frame in
                    chipFrames[id] = frame
                }
                .transition(.paneChip(reduceMotion: reduceMotion))
            }
        }
        .coordinateSpace(.named(Self.space))
        .animation(PaneMetrics.minimize, value: minimized.map(\.id))
        .onChange(of: tab.panes.map(\.id)) { _, ids in
            chipFrames = chipFrames.filter { ids.contains($0.key) }
        }
    }

    /// How a pane goes out of sight when it is minimized, and comes back.
    private func minimizedFade(_ isMinimized: Bool) -> Animation? {
        guard !reduceMotion else { return .easeInOut(duration: 0.15) }
        return isMinimized ? .linear(duration: 0.08).delay(PaneMetrics.minimizeDuration + 0.02) : nil
    }

    /// Where a minimized pane goes: its chip, or where a new chip appears before it has been laid out.
    private func chipFrame(of paneID: UUID, in bounds: CGRect) -> CGRect {
        let width = PaneMetrics.chipWidths.lowerBound * 2
        return chipFrames[paneID] ?? CGRect(
            x: bounds.maxX - width, y: bounds.maxY + PaneMetrics.gutter, width: width, height: PaneMetrics.chipHeight
        )
    }

    private var panes: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let visible = tab.arrangement(in: bounds, spacing: PaneMetrics.gutter)
            // Panes hidden behind an expanded one keep their split frames, so they don't lay out again.
            let resting = tab.layout?.arrangement(in: bounds, spacing: PaneMetrics.gutter).frames ?? [:]
            let floating = tab.floatFrames(in: bounds)
            let drop = move.flatMap { dropTarget(for: $0.paneID, at: $0.location, in: visible) }
            // The pane in the top leading corner takes the window buttons.
            let corner = holdsWindowControls ? visible.frames.first { $0.value.minX < 1 && $0.value.minY < 1 } : nil

            ZStack(alignment: .topLeading) {
                ForEach(tab.panes) { pane in
                    // How far up the pile of floating panes this one is. Nil for a pane that isn't showing as one.
                    let level = floating.firstIndex { $0.id == pane.id }
                    let isVisible = visible.frames[pane.id] != nil || level != nil
                    // A minimized pane keeps the frame it was floating at. It is squeezed into its chip.
                    let frame = visible.frames[pane.id] ?? level.map { floating[$0].frame }
                        ?? tab.float(pane.id)?.frame(in: bounds) ?? resting[pane.id] ?? bounds
                    // Whatever floats above this pane takes the clicks that land on it.
                    let covered = floating[((level ?? -1) + 1)...].map { float in
                        float.frame.insetBy(dx: -PaneMetrics.floatGrip, dy: -PaneMetrics.floatGrip)
                            .offsetBy(dx: -frame.minX, dy: -frame.minY)
                    }
                    let isMinimized = tab.float(pane.id)?.isMinimized == true
                    let description = description(of: pane)
                    let hasFocus = tab.focusedPaneID == pane.id
                    // A floating pane with focus has a firmer edge, to go with its shadow.
                    let outline: PaneOutline = hasFocus && level != nil ? .strong : .faint
                    // What is in the panes without focus is dimmed, which is how the one with it is told apart.
                    // Not in one on its way to its chip, which gives up the focus as it sets off.
                    let isDimmed = tab.focusedPaneID != nil && !hasFocus && !isMinimized
                    PanePlacement(
                        paneID: pane.id, frame: frame, bounds: bounds, isFloating: level != nil,
                        outline: outline, surface: description.surface,
                        chip: chipFrame(of: pane.id, in: bounds), minimized: isMinimized && !reduceMotion ? 1 : 0,
                        drag: floatDrag
                    ) {
                        store.setFloatFrame($0, of: pane.id)
                    } chipLabel: {
                        PaneChip(description: description, restore: {}, close: {})
                    } content: {
                        PaneCard(
                            store: store, tab: tab, pane: pane, isActive: isActive,
                            isVisible: isActive && isVisible && !isMinimized,
                            isFloating: level != nil || isMinimized,
                            windowRole: windowRole(of: pane.id, corner: corner?.key), covered: covered,
                            commands: commands, description: description, content: content, move: _move
                        ) { location in
                            if let target = dropTarget(for: pane.id, at: location, in: visible) {
                                store.movePane(pane.id, beside: target.paneID, direction: target.direction)
                            }
                        }
                        .paneDimmed(isDimmed, surface: description.surface)
                        .overlay {
                            // A wash rather than opacity: fading the card would let its outline's shadow show
                            // through, and can't fade content drawn by AppKit views.
                            if move?.paneID == pane.id {
                                RoundedRectangle(cornerRadius: PaneMetrics.paneRadius)
                                    .fill(Color.paneGutter.opacity(0.6))
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .paneColorScheme(description.colorScheme)
                    .animation(PaneMetrics.minimize, value: isMinimized)
                    .opacity(isVisible ? 1 : 0)
                    // A pane that has turned into its chip gives way to the chip once it is there, and one
                    // turning back is in sight from the start.
                    .animation(minimizedFade(isMinimized), value: isMinimized)
                    .allowsHitTesting(isVisible)
                    .accessibilityHidden(!isVisible)
                    // Floating panes sit above the split, its dividers and a drop's highlight. So does one on
                    // its way into its chip, or out of it.
                    .zIndex(level.map { Double(10 + $0) } ?? (isMinimized ? 500 : isVisible ? 1 : 0))
                }
                ForEach(visible.dividers) { divider in
                    handle(for: divider)
                }
                if let drop, let frame = visible.frame(of: drop, spacing: PaneMetrics.gutter) {
                    PaneDropHighlight()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .zIndex(3)
                        .transition(.opacity)
                }
                if let move, let pane = tab.pane(move.paneID) {
                    PaneMoveChip(description: description(of: pane))
                        .position(x: move.location.x, y: move.location.y + 24)
                        .zIndex(1000)
                }
            }
            .followsPointer(for: floatDrag)
            .coordinateSpace(.named(PaneMove.space))
            .environment(floatDrag)
            .animation(dragOrigin == nil ? .easeInOut(duration: 0.15) : nil, value: tab.layout)
            .animation(.easeInOut(duration: 0.15), value: tab.expandedPaneID)
            // Not for a pane that is minimized or brought back, which takes its time getting to its chip.
            .animation(.easeInOut(duration: 0.15), value: Set(tab.floats.map(\.id)))
            .animation(.easeInOut(duration: 0.1), value: drop)
        }
        // Floating panes are placed in this area and kept inside it, whichever tab they are in.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { store.paneAreaSize = $0 }
    }

    /// A floating pane never holds the window buttons: it isn't in `corner`, which comes from the split.
    private func windowRole(of paneID: UUID, corner: UUID?) -> PaneWindowRole {
        guard holdsWindowControls else { return .none }
        return paneID == corner ? .titleBar : .beside
    }

    /// How a pane appears in the chrome. An empty pane has no route to describe, so it gets a stand-in title.
    private func description(of pane: Pane<Route>) -> PaneDescription<Route> {
        pane.route.map(describe) ?? PaneDescription(store.configuration.newPaneTitle)
    }

    /// Where dropping a pane at `location` would put it, or nil when a drop there would change nothing.
    private func dropTarget(
        for paneID: UUID, at location: CGPoint, in arrangement: SplitLayout.Arrangement
    ) -> SplitLayout.DropTarget? {
        guard let target = arrangement.dropTarget(at: location, spacing: PaneMetrics.gutter),
              tab.layout?.moving(paneID, beside: target.paneID, direction: target.direction) != nil
        else { return nil }
        return target
    }

    private func handle(for divider: SplitLayout.Divider) -> some View {
        let isHorizontal = divider.axis == .horizontal
        let minimum = divider.extent > 0 ? Double(PaneMetrics.minimumPaneLength / divider.extent) : 0.5

        return Color.clear
            .contentShape(Rectangle())
            .frame(width: divider.frame.width, height: divider.frame.height)
            .position(x: divider.frame.midX, y: divider.frame.midY)
            .zIndex(2)
            #if os(macOS)
            .pointerStyle(isHorizontal ? .columnResize : .rowResize)
            #endif
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        guard divider.extent > 0 else { return }
                        let origin = dragOrigin ?? divider.leadingShare
                        dragOrigin = origin
                        let distance = isHorizontal ? value.translation.width : value.translation.height
                        store.resize(
                            tab: tab.id, split: divider.splitID, divider: divider.index,
                            to: origin + Double(distance / divider.extent), minimum: minimum
                        )
                    }
                    .onEnded { _ in dragOrigin = nil }
            )
            // A double click evens out the two sides. It is heard alongside the drag, which a click that
            // doesn't move never starts.
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    store.balance(tab: tab.id, split: divider.splitID, divider: divider.index)
                }
            )
            .accessibilityHidden(true)
    }
}

/// A pane's part in standing in for the window's title bar while the top bar is hidden.
enum PaneWindowRole {
    /// The top bar is showing, and the panes sit below it.
    case none
    /// The pane in the top leading corner. Its title bar holds the window buttons, and dragging it moves the
    /// window instead of the pane.
    case titleBar
    /// Any other pane. Its title bar may reach into the window's title bar area, where a drag would move the
    /// window unless it is stopped.
    case beside
}

/// A pane on its way to a new place in the tab.
private struct PaneMove: Equatable {
    /// The coordinate space `location` is measured in: the area the tab's panes are laid out in.
    static let space = "PaneSplitView"

    var paneID: UUID
    var location: CGPoint
}

/// Marks the half of a pane that a dragged pane would take.
private struct PaneDropHighlight: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.paneRadius)
        shape
            .fill(Color.accentColor.opacity(0.16))
            .overlay { shape.strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The dragged pane's icon and title, following the pointer.
private struct PaneMoveChip<Route: PaneRoute>: View {
    let description: PaneDescription<Route>

    var body: some View {
        HStack(spacing: 4) {
            if let icon = description.icon {
                PaneIconView(icon)
            }
            Text(description.title)
                .foregroundStyle(Color.paneLabel)
                .lineLimit(1)
        }
        .font(.pane)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            Capsule()
                .fill(Color.paneSurface)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
        }
        .overlay { Capsule().strokeBorder(Color.paneSeparator) }
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Draws a pane as a rounded card and puts it where it goes in the tab's area.
///
/// A floating pane that is being dragged or resized goes where the drag has taken it. Only this view reads the
/// drag, so a step of it moves the one pane and leaves the rest of the window as it was.
///
/// A minimized pane turns into its chip: the card takes the chip's place and size, with what was in it
/// shrinking away as the chip's icon and title come in. The card then looks just like the chip in the row
/// below, which takes over from it. Everything about the change follows `minimized`, which is animated, so
/// the card's outline, what is in it and where it is stay in step.
private struct PanePlacement<Content: View, Chip: View>: View, @preconcurrency Animatable {
    let paneID: UUID
    /// Where the pane rests, in the tab's area.
    let frame: CGRect
    /// The tab's area.
    let bounds: CGRect
    /// Whether the pane is showing as a floating one.
    let isFloating: Bool
    let outline: PaneOutline
    /// The color behind the pane, in place of the usual surface.
    var surface: Color?
    /// Where the pane's chip is, or would be, in the tab's area.
    let chip: CGRect
    /// How far the pane is toward being its chip: 0 for a pane, 1 for a chip.
    var minimized: CGFloat
    let drag: PaneFloatDrag
    /// Keeps the frame a drag ended on.
    let commit: (CGRect) -> Void
    /// The pane's chip, as it is drawn in the row of minimized panes.
    @ViewBuilder let chipLabel: Chip
    @ViewBuilder let content: Content

    var animatableData: CGFloat {
        get { minimized }
        set { minimized = newValue }
    }

    var body: some View {
        let frame = (isFloating ? drag.frame(of: paneID) : nil) ?? frame
        let progress = min(max(minimized, 0), 1)
        let card = Self.card(from: frame, to: chip, progress: progress)
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.paneRadius)

        content
            // What is in the pane keeps its size on the way to the chip, so nothing in it is laid out again.
            // It shrinks with the card's width, and the card cuts off what no longer fits.
            .frame(width: frame.width, height: frame.height)
            // Moves what is in the pane as one thing. Without it each view inside works out where it is
            // again at every step of a drag.
            .geometryGroup()
            // Gone by the time the card is most of the way there, as the chip's label comes in.
            .opacity(1 - Self.ramp(progress, from: 0.2, to: 0.7))
            .scaleEffect(card.width / max(frame.width, 1), anchor: .topLeading)
            .frame(width: card.width, height: card.height, alignment: .topLeading)
            .overlay(alignment: .top) {
                if progress > 0 {
                    chipLabel
                        .opacity(Self.ramp(progress, from: 0.5, to: 0.9))
                        .transition(.identity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(shape)
            // A floating pane's see-through surface turns solid early on, so the card stays a card all the
            // way to the chip. Its shadow goes more slowly.
            .paneSurface(
                shape, outline: progress > 0 ? .faint : outline,
                floating: isFloating || progress > 0 ? 1 - progress : 0,
                solid: isFloating || progress > 0 ? Self.ramp(progress, from: 0, to: 0.3) : 1,
                fill: surface
            )
            .overlay {
                if isFloating {
                    PaneFloatResizer(frame: frame, bounds: bounds) { resized in
                        _ = drag.begin(paneID, at: frame)
                        drag.move(to: resized)
                    } onEnded: {
                        if let frame = drag.end(paneID) { commit(frame) }
                    }
                }
            }
            .position(x: card.midX, y: card.midY)
    }

    /// How far `progress` is from one point to another, from 0 to 1.
    static func ramp(_ progress: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        min(max((progress - start) / (end - start), 0), 1)
    }

    /// Where the card is, part of the way from the pane's frame to its chip's.
    static func card(from frame: CGRect, to chip: CGRect, progress: CGFloat) -> CGRect {
        func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
        return CGRect(
            x: mix(frame.minX, chip.minX), y: mix(frame.minY, chip.minY),
            width: mix(frame.width, chip.width), height: mix(frame.height, chip.height)
        )
    }
}

/// What is inside a pane: its title bar above the app's content. An empty pane shows the command palette where
/// its content would be. `PanePlacement` draws the card around it.
private struct PaneCard<Route: PaneRoute, Content: View>: View {
    let store: PaneStore<Route>
    let tab: PaneTab<Route>
    let pane: Pane<Route>
    let isActive: Bool
    /// Whether the pane can be seen.
    let isVisible: Bool
    /// Whether the pane is showing as a floating one. A floating pane that is expanded fills the tab like any
    /// other, and isn't.
    let isFloating: Bool
    let windowRole: PaneWindowRole
    /// The parts of the card that floating panes are drawn over, in the card's coordinates.
    let covered: [CGRect]
    let commands: [PaneCommandSection]
    let description: PaneDescription<Route>
    let content: (PaneContext<Route>) -> Content
    let move: GestureState<PaneMove?>
    /// Called when a drag of this pane's title bar ends, with where it ended.
    let onDrop: (CGPoint) -> Void

    var body: some View {
        // Whether this is the pane the keyboard and the commands go to.
        let isFocused = tab.focusedPaneID == pane.id && isActive

        VStack(spacing: 0) {
            PaneTitleBar(
                store: store, tab: tab, pane: pane, description: description, isFocused: isFocused,
                isFloating: isFloating, windowRole: windowRole, move: move, onDrop: onDrop
            )
            Group {
                if let route = pane.route {
                    content(PaneContext(
                        store: store, paneID: pane.id, tabID: tab.id, route: route, isFocused: isFocused,
                        isVisible: isVisible
                    ))
                        // Navigating gives the content a fresh identity, as pushing onto a navigation stack would.
                        .id(description.contentIdentity(of: route))
                } else if store.configuration.showsCommandPalette {
                    palette(isFocused: isFocused)
                        .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    Color.clear
                }
            }
            // A minimum of zero keeps content that wants more room from pushing the card past its frame.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .onPaneClick(isEnabled: isActive, covered: covered) { store.focus(pane.id) }
    }

    /// The palette for an empty pane. Each empty pane shows one, and the focused pane's is the one that takes
    /// the keyboard and shows a command's prompt, with what the prompt said if it refused.
    private func palette(isFocused: Bool) -> some View {
        PaneCommandPalette(
            sections: commands,
            placeholder: store.configuration.palettePlaceholder,
            placement: .pane,
            isActive: isFocused,
            promptID: Binding {
                isFocused ? store.palettePromptID : nil
            } set: { id in
                if isFocused { store.palettePromptID = id }
            },
            refusal: Binding {
                isFocused ? store.paletteRefusal : nil
            } set: { message in
                if isFocused { store.paletteRefusal = message }
            },
            onSubmit: { prompt, text in store.submit(text, to: prompt) },
            onDismiss: { store.dismissPalette() }
        )
        // Puts the palette where it sits in an empty tab, for a pane at the top of the tab.
        .padding(.top, PaneMetrics.paletteOffset - PaneMetrics.titleBarHeight)
        .onChange(of: isFocused) {
            // A prompt belongs to the pane it was asked in, so it doesn't follow focus to another empty pane.
            if !isFocused { store.palettePromptID = nil }
        }
    }
}

/// The bar at the top of a pane: back and forward, the breadcrumb, and the controls that split, float, expand
/// and close it. A floating pane has a control that minimizes it in place of the ones that split.
/// When the pane is too narrow for all of it, the breadcrumb and the controls collapse. A right click on the
/// bar, or a long press where there is no pointer, brings up a menu that chooses which of its parts show.
///
/// A route that is typed has a field where the breadcrumb would be (`PaneAddress`). It takes whatever room
/// the buttons leave, and goes when the bar is too narrow for a title.
private struct PaneTitleBar<Route: PaneRoute>: View {
    let store: PaneStore<Route>
    let tab: PaneTab<Route>
    let pane: Pane<Route>
    let description: PaneDescription<Route>
    /// Whether this is the pane the keyboard and the commands go to.
    let isFocused: Bool
    /// Whether the pane is showing as a floating one, which can be dragged about. Its controls are a floating
    /// pane's whether or not it is: an expanded one fills the tab and still is one.
    let isFloating: Bool
    let windowRole: PaneWindowRole
    let move: GestureState<PaneMove?>
    let onDrop: (CGPoint) -> Void

    @Environment(PaneWindowControls.self) private var windowControls
    @Environment(PaneFloatDrag.self) private var floatDrag
    /// Whether the address field is being typed in, and what has been typed.
    @State private var isEditingAddress = false
    @State private var addressDraft = ""

    private static var padding: CGFloat { PaneMetrics.barPadding }

    /// A field with nowhere to be yet is typed in from the start, while its pane has the focus.
    private var startsInAddress: Bool {
        isFocused && description.address?.text.isEmpty == true
    }

    /// A pane can be dragged elsewhere when there is another pane showing to drop it on. The pane holding the
    /// window buttons stays put: dragging its title bar moves the window, and the other panes are moved around it.
    private var canMove: Bool {
        store.configuration.allowsSplits && !isFloating && tab.tiledPaneIDs.count > 1 && tab.expandedPaneID == nil
            && windowRole != .titleBar
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(.regular)
            bar(.compact)
            bar(.minimal)
            bar(.untitled)
            bar(.bare)
            bar(.menuOnly)
        }
        .font(.pane)
        // Narrower than the barest bar, the trailing end is cut off rather than spilling out of the pane.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .frame(height: PaneMetrics.titleBarHeight)
        .clipped()
        // Behind the controls and inside the bar's own shape, so the bare parts of the bar take the drag.
        .movesWindow(isEnabled: windowRole == .titleBar)
        .contentShape(Rectangle())
        // On the whole bar, crumbs and buttons included, so there is always somewhere to bring the menu up
        // from, however little the bar shows and however much of it a long title takes.
        .contextMenu {
            if store.configuration.allowsTitleBarCustomization {
                PaneTitleBarMenu(store: store)
            }
        }
        // Simultaneous, so a drag can start on a button as well as on the bare bar. In a narrow pane there is
        // little else to grab. A breadcrumb with a menu takes the press for itself, so a drag can't start there.
        // Nor while an address is being typed, when a drag across it selects what was typed.
        .simultaneousGesture(moveGesture, isEnabled: canMove && !isEditingAddress)
        .simultaneousGesture(floatGesture, isEnabled: isFloating && !isEditingAddress)
        .onChange(of: startsInAddress, initial: true) { _, starts in
            if starts { beginEditingAddress() }
        }
        .onChange(of: isFocused) { _, isFocused in
            // Text in a pane is that pane's to give up when it stops being the focused one.
            if !isFocused { isEditingAddress = false }
        }
        .onChange(of: store.addressRequest) { _, request in
            if request?.paneID == pane.id { beginEditingAddress() }
        }
        .blocksWindowDrag(isEnabled: (canMove || isFloating) && windowRole == .beside)
        .onWindowControlsChange(
            isEnabled: windowRole == .titleBar,
            leadingInset: store.configuration.alignsWindowControls ? Self.padding : nil
        ) {
            windowControls.frame = $0
        }
    }

    /// Dragging the title bar carries the pane to a new place in the tab.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(PaneMove.space))
            .updating(move) { value, state, _ in
                state = PaneMove(paneID: pane.id, location: value.location)
            }
            .onEnded { onDrop($0.location) }
    }

    /// Dragging a floating pane's title bar moves the pane about over the others. The store is told where it
    /// went when the drag ends.
    private var floatGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(PaneMove.space))
            .onChanged { value in
                let bounds = store.paneBounds
                guard let resting = tab.float(pane.id)?.frame(in: bounds) else { return }
                let origin = floatDrag.begin(pane.id, at: resting)
                // On a Mac the pane follows the pointer's own events, which are ahead of what a gesture hears.
                guard !floatDrag.isFollowingPointer else { return }
                let start = value.startLocation
                let place = { (location: CGPoint) in
                    PaneFloat.fit(origin.offsetBy(dx: location.x - start.x, dy: location.y - start.y), in: bounds)
                }
                floatDrag.move(to: place(value.location))
                floatDrag.followPointer(place)
            }
            .onEnded { _ in
                if let frame = floatDrag.end(pane.id) { store.setFloatFrame(frame, of: pane.id) }
            }
    }

    private func bar(_ density: PaneTitleBarDensity) -> some View {
        let content = PaneTitleBarContent(
            parts: store.titleBarParts, density: density, allowsSplits: store.configuration.allowsSplits,
            isFloating: tab.isFloating(pane.id)
        )
        return HStack(spacing: 8) {
            if windowRole == .titleBar, let frame = windowControls.frame {
                // Keeps the bar's content clear of the window buttons.
                Color.clear.frame(width: max(0, frame.maxX - Self.padding))
            }
            if content.showsNavigation {
                HStack(spacing: 4) {
                    PaneGlyphButton(symbol: "chevron.left", help: "Back", isEnabled: pane.history.canGoBack) {
                        store.goBack(pane.id)
                    }
                    PaneGlyphButton(symbol: "chevron.right", help: "Forward", isEnabled: pane.history.canGoForward) {
                        store.goForward(pane.id)
                    }
                }
            }
            if let breadcrumb = content.breadcrumb {
                if let address = description.address {
                    // The field takes the room a spacer would.
                    addressField(address, shortens: content.shortensTitle)
                } else {
                    self.breadcrumb(breadcrumb, shortensTitle: content.shortensTitle)
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
            }
            if !content.menu.isEmpty || !content.buttons.isEmpty {
                controls(content)
            }
        }
        .padding(.horizontal, Self.padding)
    }

    // MARK: Breadcrumb

    private func breadcrumb(_ breadcrumb: PaneTitleBarContent.Breadcrumb, shortensTitle: Bool) -> some View {
        HStack(spacing: 0) {
            if breadcrumb != .current {
                ForEach(Array(description.ancestors.enumerated()), id: \.offset) { _, crumb in
                    PaneCrumbButton(
                        title: crumb.title, icon: crumb.icon, route: crumb.route, menu: crumb.menu,
                        isCurrent: false, showsTitle: breadcrumb == .titles || crumb.icon == nil
                    ) { route in
                        store.open(route, from: pane.id)
                    }
                }
            }
            PaneCrumbButton(
                title: description.title, icon: description.icon, route: pane.route, menu: description.menu,
                isCurrent: true, showsTitle: true,
                // Past the regular bar the title may be cut short, so a bar counts as fitting with part of it
                // showing.
                titleFittingWidth: shortensTitle ? PaneMetrics.minimumTitleWidth : nil
            ) { route in
                store.open(route, from: pane.id)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: Address

    private func addressField(_ address: PaneAddress<Route>, shortens: Bool) -> some View {
        PaneAddressField(
            title: address.title, placeholder: address.placeholder,
            fittingWidth: shortens ? PaneMetrics.minimumAddressWidth : PaneMetrics.addressWidth,
            draft: $addressDraft, isEditing: $isEditingAddress, begin: beginEditingAddress
        ) {
            let typed = addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty, let route = address.resolve(typed) else { return }
            isEditingAddress = false
            store.open(route, from: pane.id)
        }
    }

    /// Starts the typing from what the field holds. Typing that is already going on keeps what was typed.
    private func beginEditingAddress() {
        guard let address = description.address, !isEditingAddress else { return }
        addressDraft = address.text
        isEditingAddress = true
    }

    // MARK: Controls

    private func controls(_ content: PaneTitleBarContent) -> some View {
        let isExpanded = tab.expandedPaneID == pane.id
        let floats = tab.isFloating(pane.id)

        return HStack(spacing: 16) {
            if !content.menu.isEmpty {
                Menu {
                    ForEach(content.menu, id: \.self) { control in
                        if control == .close {
                            Divider()
                        }
                        Button(
                            control.title(isExpanded: isExpanded, isFloating: floats),
                            systemImage: control.symbol(isExpanded: isExpanded)
                        ) {
                            perform(control)
                        }
                        .disabled(!control.isEnabled(for: pane.id, in: tab))
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 13)
                        .contentShape(Rectangle().inset(by: -6))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Pane Options")
            }
            ForEach(content.buttons, id: \.self) { control in
                PaneGlyphButton(
                    symbol: control.symbol(isExpanded: isExpanded),
                    help: control.title(isExpanded: isExpanded, isFloating: floats),
                    isEnabled: control.isEnabled(for: pane.id, in: tab), isOn: control == .float && floats
                ) {
                    perform(control)
                }
            }
        }
    }

    private func perform(_ control: PaneTitleBarControl) {
        switch control {
        case .splitRight: store.split(.right, pane: pane.id)
        case .splitDown: store.split(.down, pane: pane.id)
        case .float: store.toggleFloating(pane.id)
        case .minimize: store.minimize(pane.id)
        case .expand: store.toggleExpanded(pane.id)
        case .close: store.closePane(pane.id)
        }
    }
}

/// The menu that chooses which parts of a pane's title bar show, a tick beside each one that does. The choice
/// is the store's, so it changes every pane at once.
private struct PaneTitleBarMenu<Route: PaneRoute>: View {
    let store: PaneStore<Route>

    var body: some View {
        let sections = store.titleBarParts.menuSections(allowsSplits: store.configuration.allowsSplits)

        ForEach(sections.indices, id: \.self) { index in
            if index > 0 {
                Divider()
            }
            ForEach(sections[index], id: \.part) { row in
                Toggle(isOn: Binding { row.isOn } set: { store.titleBarParts.setShown($0, row.part) }) {
                    if let symbol = row.symbol {
                        Label(row.title, systemImage: symbol)
                    } else {
                        Text(row.title)
                    }
                }
            }
        }
    }
}
