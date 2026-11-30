import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @Bindable var viewModel: EditorViewModel
    @FocusState private var titleFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("Luminotes.justifyText") private var justifyText = true
    @AppStorage("Luminotes.appearance") private var appearanceMode = "light"
    @AppStorage(BlockTypography.bodyFontSizeKey) private var bodyFontSize = 16.0
    @AppStorage("Luminotes.editorWidth") private var editorWidth = 872.0
    @State private var scrollToBottomToken = UUID()
    @StateObject private var marquee = BlockMarqueeState()
    @State private var titleDraft = ""
    @State private var titleDraftNoteID: UUID?
    @State private var viewportSize: CGSize = .zero
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        titleField
                        noteProperties
                        blockRows
                        addBlockSpace
                    }
                    .frame(maxWidth: editorWidth, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 52)
                    .padding(.bottom, 60)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollIndicators(.hidden)
                .onDrop(
                    of: [.fileURL, .url],
                    delegate: BlockDropDelegate(
                        targetID: nil,
                        viewModel: viewModel,
                        dropTarget: $viewModel.dropTarget
                    )
                )
                .id(viewModel.note.id)
                .onChange(of: scrollToBottomToken) { _, _ in
                    // A lazy stack realizes more rows as we scroll, so the
                    // bottom sentinel keeps moving. Chase it for a few layout
                    // passes so one click reaches the real end of the note.
                    for delay in [0.0, 0.05, 0.15, 0.3, 0.5] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                            proxy.scrollTo("editorBottom", anchor: .bottom)
                        }
                    }
                }
            }

            topBar
                .padding(.leading, viewModel.isSidebarVisible ? 16 : 92)
                .padding(.trailing, 16)
                .padding(.top, 12)
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .topLeading) {
            if viewModel.canGoBack {
                backButton
            }
        }
        .coordinateSpace(name: "EditorViewport")
        .background(
            BlockSelectionMonitor(viewModel: viewModel, marquee: marquee)
        )
        .environment(\.editorViewportSize, viewportSize)
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            // The slash menu anchors to its block row but still needs the
            // viewport bounds to decide whether it fits below the row.
            guard size != viewportSize else { return }
            viewportSize = size
        }
        .overlay {
            if let rect = marquee.rect, rect.width > 1, rect.height > 1 {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.accentColor.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.55), lineWidth: 1)
                    )
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
            }
        }
        .navigationTitle(viewModel.note.title.isEmpty ? "Untitled" : viewModel.note.title)
        .onChange(of: viewModel.titleFocusRequest) { _, _ in
            titleFocused = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                commitTitleDraft()
                viewModel.saveNow()
            }
        }
        .onAppear {
            if viewModel.note.blocks.isEmpty {
                viewModel.appendParagraph()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if viewModel.focusedBlockID == nil {
                    titleFocused = false
                    if let first = viewModel.note.blocks.first(where: { $0.type.isFocusableForNavigation }) {
                        viewModel.requestFocus(first.id, selection: 0)
                    }
                }
            }
        }
    }

    private var isDark: Bool {
        appearanceMode == "dark" || (appearanceMode == "system" && colorScheme == .dark)
    }

    private var backButton: some View {
        Button {
            viewModel.goBack()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plainPointer)
        .glassPanel(cornerRadius: 10)
        .padding(.leading, (viewModel.isSidebarVisible ? 16 : 92) + 49)
        .padding(.top, 54)
        .help("Back to database")
    }

    private var topBar: some View {
        HStack(spacing: 9) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    viewModel.toggleSidebar()
                }
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
            .help("Toggle sidebar")

            breadcrumb
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                appearanceMode = isDark ? "light" : "dark"
            } label: {
                Image(systemName: isDark ? "sun.max" : "moon")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
            .help(isDark ? "Switch to light mode" : "Switch to dark mode")
            .contextMenu {
                Button("Use System Appearance") {
                    appearanceMode = "system"
                }
            }

            Button {
                justifyText.toggle()
            } label: {
                Image(systemName: justifyText ? "text.justify" : "text.alignleft")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(justifyText ? Palette.primaryText : Palette.secondaryText)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
            .help(justifyText ? "Use left-aligned text" : "Justify text")

            Button {
                scrollToBottomToken = UUID()
            } label: {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
            .help("Go to bottom")

            SaveStatusView(state: viewModel.saveState)

            fileActionsMenu
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .glassPanel(cornerRadius: 16, tint: Palette.sidebarTint)
    }

    @ViewBuilder
    private var breadcrumb: some View {
        if viewModel.isProjectOpen {
            HStack(spacing: 5) {
                Text(viewModel.projectName)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)

                if !viewModel.currentFileName.isEmpty {
                    Text("/")
                        .foregroundStyle(Palette.tertiaryText)
                    Text(viewModel.currentFileName)
                        .foregroundStyle(Palette.primaryText)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 11, weight: .medium))
        } else {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 10.5, weight: .medium))
                Text("Luminotes")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Palette.secondaryText)
        }
    }

    private var fileActionsMenu: some View {
        Menu {
            Button {
                viewModel.newNote()
            } label: {
                Label("New Note", systemImage: "square.and.pencil")
            }

            Button {
                viewModel.focusTitle()
            } label: {
                Label("Rename Note…", systemImage: "character.cursor.ibeam")
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Button {
                viewModel.openProjectPanel()
            } label: {
                Label("Open Folder…", systemImage: "folder")
            }

            if viewModel.isProjectOpen {
                Button {
                    viewModel.revealCurrentFileInFinder()
                } label: {
                    Label("Reveal in Finder", systemImage: "finder")
                }

                Button {
                    viewModel.closeProject()
                } label: {
                    Label("Close Project", systemImage: "xmark.circle")
                }
            }

            Divider()

            Button {
                viewModel.exportMarkdown()
            } label: {
                Label("Export as Markdown…", systemImage: "square.and.arrow.up")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .pointingHandCursor()
        .menuIndicator(.hidden)
        .help("Note actions")
    }

    @ViewBuilder
    private var noteProperties: some View {
        if let fileURL = viewModel.currentFileURL {
            NoteDatabasePropertiesView(viewModel: viewModel, fileURL: fileURL)
        }
    }

    private var titleField: some View {
        TextField("Untitled", text: $titleDraft, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 40 * CGFloat(bodyFontSize / 16), weight: .bold))
            .foregroundStyle(Palette.primaryText)
            .lineLimit(1...3)
            .focused($titleFocused)
            .padding(.horizontal, 66)
            .padding(.top, 16)
            .padding(.bottom, 18)
            .onChange(of: titleDraft) { _, draft in
                viewModel.updateTitleDraft(draft)
            }
            .onChange(of: titleFocused) { _, focused in
                if !focused {
                    commitTitleDraft()
                }
            }
            .onChange(of: viewModel.note.id) { _, _ in
                syncTitleDraft()
            }
            .onChange(of: viewModel.currentFileURL) { _, _ in
                syncTitleDraft()
            }
            .onAppear {
                syncTitleDraft()
            }
            .onDisappear {
                // The scroll view is re-identified per note, so only commit
                // when this draft still belongs to the visible note.
                if titleDraftNoteID == viewModel.note.id {
                    commitTitleDraft()
                }
            }
            .onSubmit {
                commitTitleDraft()
                viewModel.focusFirstBlock()
            }
    }

    private func syncTitleDraft() {
        titleDraft = viewModel.note.title
        titleDraftNoteID = viewModel.note.id
    }

    private func commitTitleDraft() {
        guard titleDraftNoteID == viewModel.note.id else { return }
        viewModel.commitTitle(titleDraft)
        syncTitleDraft()
    }

    @ViewBuilder
    private var blockRows: some View {
        ForEach(viewModel.visibleRows) { row in
            blockRow(for: row.block, number: row.listNumber)
                .equatable()
                .padding(.trailing, 66)
                .background {
                    if viewModel.isBlockSelected(row.block.id) {
                        Color.accentColor.opacity(0.12)
                    }
                }
                .zIndex(viewModel.slashMenu?.blockID == row.block.id ? 1 : 0)
                .id(row.id)
        }

        endDropZone
            .padding(.trailing, 66)
    }

    private func blockRow(for block: Block, number: Int?) -> BlockRowView {
        BlockRowView(
            viewModel: viewModel,
            block: block,
            number: number,
            slashMenu: viewModel.slashMenu?.blockID == block.id ? viewModel.slashMenu : nil,
            dropBefore: viewModel.dropTarget == .before(block.id),
            focusRequest: viewModel.focusRequest?.blockID == block.id
                ? viewModel.focusRequest
                : nil
        )
    }

    private var endDropZone: some View {
        Color.clear
            .frame(height: 84)
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.appendParagraph()
            }
            .onDrop(
                of: [.text, .fileURL, .url],
                delegate: BlockDropDelegate(
                    targetID: nil,
                    viewModel: viewModel,
                    dropTarget: $viewModel.dropTarget
                )
            )
            .overlay(alignment: .top) {
                if viewModel.dropTarget == .end {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(height: 2)
                        .offset(y: -2)
                }
            }
    }

    private var addBlockSpace: some View {
        Color.clear
            .frame(height: 36)
            .id("editorBottom")
    }

}

private struct SaveStatusView: View {
    let state: SaveState

    private var color: Color {
        switch state {
        case .saved: return Palette.tertiaryText
        case .saving: return Color.orange.opacity(0.8)
        case .error: return Color.red.opacity(0.8)
        }
    }

    private var label: String {
        switch state {
        case .saved: return "Saved"
        case .saving: return "Saving…"
        case .error: return "Couldn't save"
        }
    }

    private var icon: String {
        switch state {
        case .saved: return "checkmark.circle"
        case .saving: return "arrow.triangle.2.circlepath"
        case .error: return "exclamationmark.triangle"
        }
    }

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 20, height: 22)
            .help(label)
            .animation(.easeInOut(duration: 0.15), value: label)
    }
}

/// Handles whole-block selection and selection keyboard commands.
///
/// Within a block, AppKit's text view owns selection. Once a drag crosses into
/// another block, this monitor switches to selecting whole blocks and resigns
/// the text view so the two selection modes never run at the same time.
private struct BlockSelectionMonitor: NSViewRepresentable {
    let viewModel: EditorViewModel
    let marquee: BlockMarqueeState

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel, marquee: marquee)
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        context.coordinator.install(for: view)
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        context.coordinator.viewModel = viewModel
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: Coordinator) {
        coordinator.remove()
    }

    final class MonitorView: NSView {
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }

    @MainActor
    final class Coordinator {
        var viewModel: EditorViewModel
        private let marquee: BlockMarqueeState
        private weak var monitorView: MonitorView?
        private var monitors: [Any] = []
        private var dragTimer: Timer?
        private var dragAnchorID: UUID?
        private var dragStartPoint: NSPoint?
        private var editorBounds: CGRect?
        private var startsInText = false
        private var isBlockDragging = false
        private var suppressedTextViews: [BlockTextView] = []
        private var ignoreNextMouseUp = false
        private var lastPollPoint: NSPoint?
        private var lastDragBlockID: UUID?

        init(viewModel: EditorViewModel, marquee: BlockMarqueeState) {
            self.viewModel = viewModel
            self.marquee = marquee
        }

        func install(for view: MonitorView) {
            monitorView = view
            let monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]
            ) { [weak self, weak view] event in
                guard let self,
                      let view,
                      let window = view.window,
                      event.window === window else {
                    return event
                }

                let point = view.convert(event.locationInWindow, from: nil)
                let insideEditor = view.bounds.contains(point)

                switch event.type {
                case .leftMouseDown:
                    guard insideEditor else {
                        self.viewModel.clearBlockSelection()
                        return event
                    }
                case .leftMouseDragged, .leftMouseUp:
                    guard insideEditor || self.isBlockDragging else {
                        return event
                    }
                case .keyDown:
                    // Selection commands must win even if a text view still
                    // holds first responder; otherwise Delete edits that block
                    // instead of removing the selection.
                    guard !self.viewModel.selectedBlockIDs.isEmpty else {
                        return event
                    }
                default:
                    return event
                }

                return self.handle(
                    event,
                    in: window,
                    editorBounds: view.bounds
                )
            }

            if let monitor {
                monitors.append(monitor)
            }
        }

        func remove() {
            stopDragPolling()
            for monitor in monitors {
                NSEvent.removeMonitor(monitor)
            }
            monitors.removeAll()
        }

        private func handle(
            _ event: NSEvent,
            in window: NSWindow,
            editorBounds: CGRect
        ) -> NSEvent? {
            switch event.type {
            case .leftMouseDown:
                return handleMouseDown(event, in: window, editorBounds: editorBounds)
            case .leftMouseDragged:
                return handleMouseDragged(event, in: window)
            case .leftMouseUp:
                if ignoreNextMouseUp {
                    ignoreNextMouseUp = false
                    return event
                }
                stopDragPolling()
                return event
            case .keyDown:
                return handleKeyDown(event, in: window)
            default:
                return event
            }
        }

        private func handleMouseDown(
            _ event: NSEvent,
            in window: NSWindow,
            editorBounds: CGRect
        ) -> NSEvent? {
            if event.modifierFlags.contains(.shift) {
                guard let blockID = Self.blockID(
                    at: event.locationInWindow,
                    in: window,
                    nearest: true
                ) else {
                    return event
                }

                if viewModel.selectedBlockIDs.isEmpty {
                    let anchor = viewModel.focusedBlockID ?? blockID
                    window.makeFirstResponder(nil)
                    viewModel.beginBlockSelection(anchor: anchor, head: blockID)
                } else {
                    viewModel.extendBlockSelection(to: blockID)
                }
                return nil
            }

            guard let hit = BlockFrameRegistry.shared.blockHit(
                at: event.locationInWindow,
                in: window,
                nearest: true
            ) else {
                viewModel.clearBlockSelection()
                stopDragPolling()
                return event
            }

            // The left edge of a row is the gutter with the insert menu and
            // drag handle. Leave it to AppKit so dragging a selected block's
            // handle can move the whole selection. Only do this when the
            // pointer is actually inside the row; the whitespace to its left
            // and right should still start a marquee selection.
            let gutterWidth: CGFloat = 58
            let point = event.locationInWindow
            let isInRow = hit.rect.contains(point)
            let isInGutter = isInRow && point.x < hit.rect.minX + gutterWidth
            if isInGutter {
                if !viewModel.selectedBlockIDs.contains(hit.id) {
                    viewModel.clearBlockSelection()
                }
                stopDragPolling()
                return event
            }

            viewModel.clearBlockSelection()
            startDragPolling(
                anchor: hit.id,
                window: window,
                startPoint: event.locationInWindow,
                editorBounds: editorBounds,
                startsInText: hit.rect.contains(event.locationInWindow) &&
                    (viewModel.note.blocks.first(where: { $0.id == hit.id })?.type.hasTextEditor ?? false)
            )
            return event
        }

        private func handleMouseDragged(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
            // A text view runs its own mouse-tracking loop, so drag events are
            // not reliably delivered to a local monitor. Poll instead.
            event
        }

        private func startDragPolling(
            anchor: UUID,
            window: NSWindow,
            startPoint: NSPoint,
            editorBounds: CGRect,
            startsInText: Bool
        ) {
            stopDragPolling()
            dragAnchorID = anchor
            dragStartPoint = monitorView?.convert(startPoint, from: nil)
            self.editorBounds = editorBounds
            self.startsInText = startsInText
            lastPollPoint = nil
            lastDragBlockID = nil

            // Delay the first tick so ordinary clicks never start polling;
            // a short drag still gets tracked from the beginning.
            let timer = Timer(
                fire: Date().addingTimeInterval(0.05),
                interval: 0.03,
                repeats: true
            ) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    self?.pollDrag(anchor: anchor, window: window)
                }
            }
            // `.common` includes the event-tracking mode used while AppKit
            // selects text, so the timer keeps firing during a drag.
            RunLoop.main.add(timer, forMode: .common)
            dragTimer = timer
        }

        private func stopDragPolling() {
            dragTimer?.invalidate()
            dragTimer = nil
            dragAnchorID = nil
            dragStartPoint = nil
            editorBounds = nil
            startsInText = false
            lastPollPoint = nil
            lastDragBlockID = nil
            if marquee.rect != nil {
                marquee.rect = nil
            }
            restoreTextSelection()
            isBlockDragging = false
        }

        private func pollDrag(anchor: UUID, window: NSWindow?) {
            guard let window else {
                stopDragPolling()
                return
            }

            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)

            // Nothing can change while the pointer is still.
            if lastPollPoint == windowPoint {
                if NSEvent.pressedMouseButtons == 0 {
                    stopDragPolling()
                }
                return
            }
            lastPollPoint = windowPoint

            let moved = hasMovedBeyondThreshold(to: windowPoint)
            if !isBlockDragging && !moved {
                if NSEvent.pressedMouseButtons == 0 {
                    stopDragPolling()
                }
                return
            }

            if let current = Self.blockID(
                at: windowPoint,
                in: window,
                nearest: true
            ) {
                if isBlockDragging {
                    if current != lastDragBlockID {
                        lastDragBlockID = current
                        viewModel.extendBlockSelection(to: current)
                    }
                    clearSuppressedSelections()
                    updateMarquee(to: windowPoint, in: window)
                } else if current != anchor || shouldStartImmediately(at: windowPoint) {
                    isBlockDragging = true
                    lastDragBlockID = current
                    suppressTextSelection(in: window)
                    endTextTracking(in: window)
                    window.makeFirstResponder(nil)
                    viewModel.beginBlockSelection(anchor: anchor, head: current)
                    updateMarquee(to: windowPoint, in: window)
                }
            }

            if NSEvent.pressedMouseButtons == 0 {
                stopDragPolling()
            }
        }

        private func handleKeyDown(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
            guard !viewModel.selectedBlockIDs.isEmpty else { return event }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

            if event.keyCode == 53 { // escape
                viewModel.clearBlockSelection()
                return nil
            }

            if event.keyCode == 51 || event.keyCode == 117 { // delete / forward delete
                viewModel.deleteSelectedBlocks()
                return nil
            }

            if flags.contains(.command) {
                switch key {
                case "c":
                    _ = viewModel.copySelectedBlocks()
                    return nil
                case "x":
                    viewModel.cutSelectedBlocks()
                    return nil
                case "a":
                    viewModel.selectAllBlocks()
                    return nil
                case "z":
                    let manager = window.firstResponder?.undoManager ?? window.undoManager
                    if flags.contains(.shift) {
                        manager?.redo()
                    } else {
                        manager?.undo()
                    }
                    return nil
                default:
                    break
                }
            }

            switch event.keyCode {
            case 126: // up
                viewModel.extendBlockSelectionBy(-1)
                return nil
            case 125: // down
                viewModel.extendBlockSelectionBy(1)
                return nil
            default:
                return event
            }
        }

        private func hasMovedBeyondThreshold(to point: NSPoint) -> Bool {
            guard let start = dragStartPoint,
                  let monitorView else {
                return false
            }
            let localPoint = monitorView.convert(point, from: nil)
            return hypot(localPoint.x - start.x, localPoint.y - start.y) > 2
        }

        private func suppressTextSelection(in window: NSWindow) {
            let textViews = BlockTextRegistry.shared.allTextViews.filter {
                $0.window === window && !$0.isHiddenOrHasHiddenAncestor
            }
            suppressedTextViews = textViews

            for textView in textViews {
                textView.setSelectedRange(
                    NSRange(location: 0, length: 0),
                    affinity: .downstream,
                    stillSelecting: false
                )
                textView.isSelectable = false
                textView.needsDisplay = true
            }
        }

        private func endTextTracking(in window: NSWindow) {
            let location = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            guard let event = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0
            ) else {
                return
            }
            ignoreNextMouseUp = true
            NSApp.postEvent(event, atStart: false)
        }

        private func restoreTextSelection() {
            for textView in suppressedTextViews {
                textView.setSelectedRange(
                    NSRange(location: 0, length: 0),
                    affinity: .downstream,
                    stillSelecting: false
                )
                textView.isSelectable = true
                textView.needsDisplay = true
            }
            suppressedTextViews = []
        }

        private func clearSuppressedSelections() {
            for textView in suppressedTextViews where textView.selectedRange().length > 0 {
                textView.setSelectedRange(
                    NSRange(location: 0, length: 0),
                    affinity: .downstream,
                    stillSelecting: false
                )
                textView.needsDisplay = true
            }
        }

        private func shouldStartImmediately(at point: NSPoint) -> Bool {
            guard !startsInText,
                  let start = dragStartPoint,
                  let monitorView else {
                return false
            }
            let localPoint = monitorView.convert(point, from: nil)
            return hypot(localPoint.x - start.x, localPoint.y - start.y) > 3
        }

        private func updateMarquee(to point: NSPoint, in window: NSWindow) {
            guard let start = dragStartPoint,
                  let monitorView,
                  let editorBounds else {
                return
            }

            let localPoint = monitorView.convert(point, from: nil)
            let rect = CGRect(
                x: min(start.x, localPoint.x),
                y: min(start.y, localPoint.y),
                width: abs(localPoint.x - start.x),
                height: abs(localPoint.y - start.y)
            ).intersection(editorBounds)

            guard !rect.isNull, rect.width > 1, rect.height > 1 else {
                if marquee.rect != nil {
                    marquee.rect = nil
                }
                return
            }
            if marquee.rect != rect {
                marquee.rect = rect
            }
        }

        private static func blockID(
            at windowPoint: NSPoint,
            in window: NSWindow,
            nearest: Bool
        ) -> UUID? {
            BlockFrameRegistry.shared.blockID(
                at: windowPoint,
                in: window,
                nearest: nearest
            )
        }
    }
}



@MainActor
private final class BlockMarqueeState: ObservableObject {
    @Published var rect: CGRect?
}

/// The editor viewport's size, published to block rows so the slash menu can
/// choose between opening below or above its owning row without installing a
/// per-row frame preference.
private struct EditorViewportSizeKey: EnvironmentKey {
    static let defaultValue: CGSize = .zero
}

extension EnvironmentValues {
    var editorViewportSize: CGSize {
        get { self[EditorViewportSizeKey.self] }
        set { self[EditorViewportSizeKey.self] = newValue }
    }
}
