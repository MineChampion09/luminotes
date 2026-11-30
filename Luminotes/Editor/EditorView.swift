import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorView: View {
    @Bindable var viewModel: EditorViewModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("Luminotes.justifyText") private var justifyText = true
    @AppStorage("Luminotes.appearance") private var appearanceMode = "light"
    @AppStorage("Luminotes.editorWidth") private var editorWidth = 872.0
    @State private var scrollToBottomToken = UUID()
    @StateObject private var marquee = BlockMarqueeState()
    @StateObject private var slashAnchor = SlashMenuAnchorState()
    @State private var viewportSize: CGSize = .zero
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear

            EditorContentListView(
                viewModel: viewModel,
                editorWidth: editorWidth,
                viewportSize: viewportSize,
                colorScheme: colorScheme,
                scrollToBottomToken: scrollToBottomToken,
                titleFocusRequest: viewModel.titleFocusRequest,
                focusRequest: viewModel.focusRequest,
                slashAnchor: slashAnchor
            )

            if let menu = viewModel.slashMenu, let frame = slashAnchor.frame {
                EditorSlashMenuOverlay(
                    viewModel: viewModel,
                    menu: menu,
                    rowFrame: frame,
                    viewportSize: viewportSize
                )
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
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                // The title row records every draft with the view model, so a
                // save flushes (and commits) a title that is still being edited.
                viewModel.saveNow()
            }
        }
        .onAppear {
            if viewModel.note.blocks.isEmpty {
                viewModel.appendParagraph()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if viewModel.focusedBlockID == nil {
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

}

// MARK: - Virtualized editor content

/// Reads the editor's row data (so observation stays here) and hands the table
/// plain values. Every child the old `LazyVStack` hosted is now a table row:
/// the title, the note properties, one row per visible block, and the trailing
/// drop/append space.
private struct EditorContentListView: View {
    @Bindable var viewModel: EditorViewModel
    let editorWidth: CGFloat
    let viewportSize: CGSize
    let colorScheme: ColorScheme
    let scrollToBottomToken: UUID
    let titleFocusRequest: UUID?
    let focusRequest: FocusRequest?
    let slashAnchor: SlashMenuAnchorState

    var body: some View {
        EditorTableView(
            viewModel: viewModel,
            rows: editorRows,
            noteID: viewModel.note.id,
            editorWidth: editorWidth,
            viewportSize: viewportSize,
            colorScheme: colorScheme,
            scrollToBottomToken: scrollToBottomToken,
            titleFocusRequest: titleFocusRequest,
            focusRequest: focusRequest,
            slashAnchor: slashAnchor
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(
            of: [.fileURL, .url],
            delegate: BlockDropDelegate(
                targetID: nil,
                viewModel: viewModel,
                dropTarget: $viewModel.dropTarget
            )
        )
    }

    /// Mirrors the old `LazyVStack` order. Reading `visibleRows` here keeps the
    /// wrapper subscribed to document changes while the table only receives
    /// plain values.
    private var editorRows: [EditorRow] {
        var rows: [EditorRow] = [EditorRow(content: .title)]

        if let fileURL = viewModel.currentFileURL {
            rows.append(EditorRow(content: .noteProperties(fileURL)))
        }

        for visible in viewModel.visibleRows {
            rows.append(EditorRow(content: .block(blockRow(for: visible))))
        }

        rows.append(
            EditorRow(
                content: .addSpace(showsDropIndicator: viewModel.dropTarget == .end)
            )
        )
        return rows
    }

    private func blockRow(for visible: VisibleRow) -> BlockRowView {
        let block = visible.block
        return BlockRowView(
            viewModel: viewModel,
            block: block,
            number: visible.listNumber,
            slashMenu: viewModel.slashMenu?.blockID == block.id ? viewModel.slashMenu : nil,
            dropBefore: viewModel.dropTarget == .before(block.id),
            focusRequest: viewModel.focusRequest?.blockID == block.id
                ? viewModel.focusRequest
                : nil,
            isBlockSelected: viewModel.isBlockSelected(block.id)
        )
    }
}

/// One table row. Block rows carry the `BlockRowView` value itself so diffing
/// reuses its `Equatable` semantics (block content, number, slash menu, drop
/// indicator, focus request, selection, view model identity).
private struct EditorRow {
    enum Content {
        case title
        case noteProperties(URL)
        case block(BlockRowView)
        case addSpace(showsDropIndicator: Bool)
    }

    let content: Content

    var id: String {
        switch content {
        case .title:
            return "title"
        case .noteProperties:
            return "noteProperties"
        case .block(let blockRow):
            return "block-" + blockRow.block.id.uuidString
        case .addSpace:
            return "addSpace"
        }
    }

    var isTitle: Bool {
        if case .title = content { return true }
        return false
    }

    var cellIdentifier: NSUserInterfaceItemIdentifier {
        switch content {
        case .title:
            return NSUserInterfaceItemIdentifier("editor-row-title")
        case .noteProperties:
            return NSUserInterfaceItemIdentifier("editor-row-properties")
        case .block:
            return NSUserInterfaceItemIdentifier("editor-row-block")
        case .addSpace:
            return NSUserInterfaceItemIdentifier("editor-row-end")
        }
    }

    func hasSameContent(as other: EditorRow) -> Bool {
        switch (content, other.content) {
        case (.title, .title):
            return true
        case let (.noteProperties(lhs), .noteProperties(rhs)):
            return lhs == rhs
        case let (.block(lhs), .block(rhs)):
            return lhs == rhs
        case let (.addSpace(lhs), .addSpace(rhs)):
            return lhs == rhs
        default:
            return false
        }
    }
}

/// The SwiftUI content of one hosted row. Keeping this a concrete type (rather
/// than `AnyView`) preserves SwiftUI identity, so re-setting `rootView` with
/// changed data updates the row instead of recreating its text views.
private struct EditorRowContent: View {
    let viewModel: EditorViewModel
    let row: EditorRow
    let editorWidth: CGFloat
    let viewportSize: CGSize
    let colorScheme: ColorScheme
    let focusTitleOnAppear: Bool
    let heightChanged: ((CGFloat) -> Void)?

    var body: some View {
        rowBody
            .frame(maxWidth: editorWidth, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .center)
            .environment(\.editorViewportSize, viewportSize)
            .environment(\.colorScheme, colorScheme)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                heightChanged?(height)
            }
    }

    @ViewBuilder
    private var rowBody: some View {
        switch row.content {
        case .title:
            EditorTitleRow(viewModel: viewModel, focusOnAppear: focusTitleOnAppear)
                .id(viewModel.note.id)
                .padding(.top, 52)

        case .noteProperties(let fileURL):
            NoteDatabasePropertiesView(viewModel: viewModel, fileURL: fileURL)
                .id(fileURL)

        case .block(let blockRow):
            blockRow
                .equatable()
                .padding(.trailing, 66)
                .id(blockRow.block.id)

        case .addSpace:
            EditorEndDropZone(viewModel: viewModel)
                .padding(.bottom, 60)
        }
    }
}

/// The title used to be a child of the editor's view; it now owns its own draft
/// state inside a row hosting view. The behavior (draft syncing, commit on
/// focus loss/disappear, focus request) matches the previous implementation.
private struct EditorTitleRow: View {
    @Bindable var viewModel: EditorViewModel
    let focusOnAppear: Bool

    @FocusState private var titleFocused: Bool
    @State private var titleDraft = ""
    @State private var titleDraftNoteID: UUID?
    @AppStorage(BlockTypography.bodyFontSizeKey) private var bodyFontSize = 16.0

    var body: some View {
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
            .onChange(of: focusOnAppear) { _, focus in
                if focus {
                    titleFocused = true
                }
            }
            .onChange(of: viewModel.note.id) { _, _ in
                syncTitleDraft()
            }
            .onChange(of: viewModel.currentFileURL) { _, _ in
                syncTitleDraft()
            }
            .onAppear {
                // A pooled row can be re-added to the window; keep a draft that
                // already belongs to this note instead of resetting it.
                if titleDraftNoteID != viewModel.note.id {
                    syncTitleDraft()
                }
                if focusOnAppear {
                    titleFocused = true
                }
            }
            .onDisappear {
                // The table reloads rows when the note changes, so only commit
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
}

/// Replaces the old `endDropZone` + `addBlockSpace` pair at the end of the
/// document: empty space that appends a block, accepts drops at the end, and
/// draws the end-of-document drop line.
private struct EditorEndDropZone: View {
    let viewModel: EditorViewModel

    var body: some View {
        VStack(spacing: 0) {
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
                        dropTarget: Binding(
                            get: { viewModel.dropTarget },
                            set: { viewModel.dropTarget = $0 }
                        )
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
                .padding(.trailing, 66)

            Color.clear
                .frame(height: 36)
        }
    }
}

/// The slash menu is rendered at the editor level rather than inside its row.
/// Table cells are separate `NSHostingView`s, and AppKit does not hit-test
/// subviews outside their parent's bounds, so a menu overflowing its row could
/// be visible but unclickable. The table publishes the owning row's viewport
/// frame instead; positioning mirrors the old row-anchored overlay.
private struct EditorSlashMenuOverlay: View {
    let viewModel: EditorViewModel
    let menu: SlashMenuState
    let rowFrame: CGRect
    let viewportSize: CGSize

    private static let menuWidth: CGFloat = 326
    private static let maxMenuContentHeight: CGFloat = 342
    private static let viewportPadding: CGFloat = 8
    private static let rowGap: CGFloat = 6

    var body: some View {
        GeometryReader { _ in
            let chromeHeight = SlashCommandMenuView.chromeHeight
            let contentEstimate = SlashCommandMenuView.estimatedContentHeight(for: menu.query)
            let estimatedTotal = min(contentEstimate, Self.maxMenuContentHeight) + chromeHeight
            let spaceBelow = viewportSize.height - rowFrame.maxY - 10
            let spaceAbove = rowFrame.minY - 10
            let placeAbove = spaceBelow < estimatedTotal && spaceAbove > spaceBelow
            let available = max(placeAbove ? spaceAbove : spaceBelow, 0)
            let maxContent = max(80, min(Self.maxMenuContentHeight, available - chromeHeight))
            let visibleContent = min(contentEstimate, maxContent)
            let totalHeight = visibleContent + chromeHeight
            let x = min(
                max(Self.viewportPadding, rowFrame.minX + 66),
                max(Self.viewportPadding, viewportSize.width - Self.menuWidth - Self.viewportPadding)
            )
            let desiredY = placeAbove
                ? rowFrame.minY - totalHeight - Self.rowGap
                : rowFrame.maxY + Self.rowGap
            let y = min(
                max(Self.viewportPadding, desiredY),
                max(Self.viewportPadding, viewportSize.height - totalHeight - Self.viewportPadding)
            )

            SlashCommandMenuView(
                viewModel: viewModel,
                menu: menu,
                maxContentHeight: maxContent
            )
            .offset(x: x, y: y)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }
}

// MARK: - Editor table

private struct EditorTableView: NSViewRepresentable {
    let viewModel: EditorViewModel
    let rows: [EditorRow]
    let noteID: UUID
    let editorWidth: CGFloat
    let viewportSize: CGSize
    let colorScheme: ColorScheme
    let scrollToBottomToken: UUID
    let titleFocusRequest: UUID?
    let focusRequest: FocusRequest?
    let slashAnchor: SlashMenuAnchorState

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel, slashAnchor: slashAnchor)
    }

    func makeNSView(context: Context) -> EditorTableScrollView {
        let scrollView = EditorTableScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .automatic
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.borderType = .noBorder
        scrollView.contentView.drawsBackground = false

        let tableView = EditorNSTableView()
        tableView.headerView = nil
        tableView.rowSizeStyle = .custom
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.selectionHighlightStyle = .none
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.usesAutomaticRowHeights = true
        tableView.floatsGroupRows = false
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.focusRingType = .none
        tableView.style = .plain
        tableView.rowHeight = 30
        tableView.autoresizingMask = [.width]
        tableView.wantsLayer = true
        tableView.layer?.backgroundColor = NSColor.clear.cgColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 1
        tableView.addTableColumn(column)
        tableView.sizeLastColumnToFit()

        scrollView.documentView = tableView

        context.coordinator.attach(tableView: tableView, scrollView: scrollView)
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        scrollView.onWidthChange = { [weak coordinator = context.coordinator] width in
            coordinator?.scrollViewWidthChanged(width)
        }

        return scrollView
    }

    func updateNSView(_ scrollView: EditorTableScrollView, context: Context) {
        context.coordinator.update(
            rows: rows,
            noteID: noteID,
            editorWidth: editorWidth,
            viewportSize: viewportSize,
            colorScheme: colorScheme,
            scrollToBottomToken: scrollToBottomToken,
            titleFocusRequest: titleFocusRequest,
            focusRequest: focusRequest
        )
    }

    static func dismantleNSView(_ scrollView: EditorTableScrollView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private let viewModel: EditorViewModel
        private let slashAnchor: SlashMenuAnchorState
        private weak var tableView: NSTableView?
        private weak var scrollView: EditorTableScrollView?
        private var boundsObserver: NSObjectProtocol?

        private var rows: [EditorRow] = []
        private var rowIndexByID: [String: Int] = [:]
        private var rowIndexByBlockID: [UUID: Int] = [:]
        private var noteID: UUID?
        private var appliedEditorWidth: CGFloat = 0
        private var appliedViewportSize: CGSize = .zero
        private var appliedColorScheme: ColorScheme = .light
        private var hasAppliedEnvironment = false
        private var lastScrollToken: UUID?
        private var lastTitleFocusToken: UUID?
        private var lastFocusToken: UUID?
        private var pendingTitleFocus = false
        private var pendingHeightRows = IndexSet()
        private var heightFlushScheduled = false
        private var reportedHeights: [String: CGFloat] = [:]
        private var focusRetryBlockID: UUID?
        private var focusRetryCount = 0
        private var allHeightsDebounce: DispatchWorkItem?
        private var slashAnchorUpdateScheduled = false
        private var didApplyInitialWidth = false

        init(viewModel: EditorViewModel, slashAnchor: SlashMenuAnchorState) {
            self.viewModel = viewModel
            self.slashAnchor = slashAnchor
        }

        func attach(tableView: NSTableView, scrollView: EditorTableScrollView) {
            self.tableView = tableView
            self.scrollView = scrollView
            let clipView = scrollView.contentView
            clipView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.viewModel.slashMenu != nil else { return }
                    self.scheduleSlashMenuAnchorUpdate()
                }
            }
        }

        func dismantle() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            boundsObserver = nil
            tableView?.dataSource = nil
            tableView?.delegate = nil
            allHeightsDebounce?.cancel()
        }

        // MARK: Update

        func update(
            rows newRows: [EditorRow],
            noteID newNoteID: UUID,
            editorWidth: CGFloat,
            viewportSize: CGSize,
            colorScheme: ColorScheme,
            scrollToBottomToken: UUID,
            titleFocusRequest: UUID?,
            focusRequest: FocusRequest?
        ) {
            guard tableView != nil else { return }
            installHeightHook()

            let noteChanged = newNoteID != noteID
            noteID = newNoteID

            let isFirstUpdate = !hasAppliedEnvironment
            let environmentChanged = isFirstUpdate
                || appliedEditorWidth != editorWidth
                || appliedViewportSize != viewportSize
                || appliedColorScheme != colorScheme
            let editorWidthChanged = appliedEditorWidth != editorWidth
            appliedEditorWidth = editorWidth
            appliedViewportSize = viewportSize
            appliedColorScheme = colorScheme
            hasAppliedEnvironment = true

            if noteChanged {
                replaceRows(newRows, scrollToTop: true)
            } else {
                applyRows(newRows)
            }

            if environmentChanged {
                // Realized rows pick up the new environment (and report new
                // heights). Offscreen rows are remeasured when they appear.
                refreshAllRealizedRows()
                if editorWidthChanged && !isFirstUpdate {
                    debounceAllRowHeights()
                }
            }

            if let lastScrollToken, lastScrollToken != scrollToBottomToken {
                scrollToBottom(chasing: true)
            }
            lastScrollToken = scrollToBottomToken

            if let titleFocusRequest, titleFocusRequest != lastTitleFocusToken {
                lastTitleFocusToken = titleFocusRequest
                pendingTitleFocus = true
                scrollToRow(0, chasing: true)
                refreshTitleRow()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.pendingTitleFocus = false
                        self.refreshTitleRow()
                    }
                }
            } else if lastTitleFocusToken == nil {
                lastTitleFocusToken = titleFocusRequest
            }

            if let focusRequest, focusRequest.token != lastFocusToken {
                lastFocusToken = focusRequest.token
                if rowIndexByBlockID[focusRequest.blockID] != nil {
                    scrollToBlock(focusRequest.blockID)
                    scheduleFocusRetry(for: focusRequest)
                }
            }

            scheduleSlashMenuAnchorUpdate()
        }

        // MARK: Row diffing

        private func replaceRows(_ newRows: [EditorRow], scrollToTop: Bool) {
            rows = newRows
            rebuildIndexes()
            reportedHeights.removeAll()
            pendingHeightRows = IndexSet()
            // `reloadData` discards all row heights; each cell reports its own
            // height again as it is created.
            tableView?.reloadData()
            if scrollToTop {
                scrollClip(toY: 0)
            }
        }

        private func applyRows(_ newRows: [EditorRow]) {
            let oldRows = rows
            let oldIDs = oldRows.map(\.id)
            let newIDs = newRows.map(\.id)

            var oldByID: [String: EditorRow] = [:]
            oldByID.reserveCapacity(oldRows.count)
            for row in oldRows {
                oldByID[row.id] = row
            }

            var changedIDs = Set<String>()
            for row in newRows {
                if let old = oldByID[row.id], !row.hasSameContent(as: old) {
                    changedIDs.insert(row.id)
                }
            }

            if oldIDs == newIDs {
                rows = newRows
                rebuildIndexes()
                if !changedIDs.isEmpty {
                    refreshRealizedRows(ids: changedIDs)
                    noteHeights(for: changedIDs)
                }
                return
            }

            let oldSet = Set(oldIDs)
            let newSet = Set(newIDs)
            let removed = IndexSet(oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) })
            let inserted = IndexSet(newIDs.indices.filter { !oldSet.contains(newIDs[$0]) })
            let survivorsOld = oldIDs.filter { newSet.contains($0) }
            let survivorsNew = newIDs.filter { oldSet.contains($0) }

            // Capture the anchor against the old rows before swapping them in.
            let reorderAnchor = survivorsOld != survivorsNew
                ? captureScrollAnchor()
                : nil

            rows = newRows
            rebuildIndexes()

            if survivorsOld != survivorsNew {
                // Rows were reordered. NSTableView has no animated move for
                // arbitrary permutations; reload and keep the first visible
                // block anchored.
                tableView?.reloadData()
                restoreScrollAnchor(reorderAnchor)
                return
            }

            tableView?.beginUpdates()
            if !removed.isEmpty {
                tableView?.removeRows(at: removed, withAnimation: [])
            }
            if !inserted.isEmpty {
                tableView?.insertRows(at: inserted, withAnimation: [])
            }
            tableView?.endUpdates()

            if !changedIDs.isEmpty {
                refreshRealizedRows(ids: changedIDs)
                noteHeights(for: changedIDs)
            }
        }

        private func rebuildIndexes() {
            rowIndexByID.removeAll(keepingCapacity: true)
            rowIndexByBlockID.removeAll(keepingCapacity: true)
            rowIndexByID.reserveCapacity(rows.count)
            for (index, row) in rows.enumerated() {
                rowIndexByID[row.id] = index
                if case .block(let blockRow) = row.content {
                    rowIndexByBlockID[blockRow.block.id] = index
                }
            }
        }

        private var allRowIndexes: IndexSet {
            IndexSet(integersIn: 0..<rows.count)
        }

        private func noteHeights(for ids: Set<String>) {
            var indexes = IndexSet()
            for (index, row) in rows.enumerated() where ids.contains(row.id) {
                indexes.insert(index)
            }
            scheduleHeightNote(indexes)
        }

        // MARK: Row views

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(
            _ tableView: NSTableView,
            viewFor tableColumn: NSTableColumn?,
            row: Int
        ) -> NSView? {
            guard rows.indices.contains(row) else { return nil }
            let editorRow = rows[row]
            let identifier = editorRow.cellIdentifier
            let cell: EditorHostingCell
            if let reused = tableView.makeView(withIdentifier: identifier, owner: nil)
                as? EditorHostingCell {
                cell = reused
            } else {
                cell = EditorHostingCell(
                    identifier: identifier,
                    rootView: makeContent(for: editorRow)
                )
            }
            configure(cell, with: editorRow)
            scheduleHeightNote(IndexSet(integer: row))
            return cell
        }

        func tableView(
            _ tableView: NSTableView,
            didAdd rowView: NSTableRowView,
            forRow row: Int
        ) {
            rowView.wantsLayer = true
            rowView.clipsToBounds = false
            rowView.layer?.masksToBounds = false
            rowView.selectionHighlightStyle = .none
        }

        private func configure(_ cell: EditorHostingCell, with row: EditorRow) {
            cell.hostingView.rootView = makeContent(for: row)
        }

        private func makeContent(for row: EditorRow) -> EditorRowContent {
            EditorRowContent(
                viewModel: viewModel,
                row: row,
                editorWidth: appliedEditorWidth,
                viewportSize: appliedViewportSize,
                colorScheme: appliedColorScheme,
                focusTitleOnAppear: pendingTitleFocus && row.isTitle,
                heightChanged: { [weak self] height in
                    self?.rowHeightChanged(rowID: row.id, height: height)
                }
            )
        }

        private func refreshRealizedRows(ids: Set<String>) {
            guard let tableView else { return }
            var changedIndexes = IndexSet()
            tableView.enumerateAvailableRowViews { [weak self] rowView, index in
                guard let self, self.rows.indices.contains(index) else { return }
                let row = self.rows[index]
                guard ids.contains(row.id) else { return }
                if let cell = rowView.view(atColumn: 0) as? EditorHostingCell {
                    self.configure(cell, with: row)
                    changedIndexes.insert(index)
                }
            }
            scheduleHeightNote(changedIndexes)
        }

        private func refreshAllRealizedRows() {
            guard let tableView else { return }
            var indexes = IndexSet()
            tableView.enumerateAvailableRowViews { [weak self] rowView, index in
                guard let self, self.rows.indices.contains(index) else { return }
                if let cell = rowView.view(atColumn: 0) as? EditorHostingCell {
                    self.configure(cell, with: self.rows[index])
                    indexes.insert(index)
                }
            }
            scheduleHeightNote(indexes)
        }

        private func refreshTitleRow() {
            guard let tableView,
                  rows.indices.contains(0),
                  rows[0].isTitle,
                  let cell = tableView.view(atColumn: 0, row: 0, makeIfNecessary: false)
                    as? EditorHostingCell else {
                return
            }
            configure(cell, with: rows[0])
        }

        // MARK: Slash menu anchor

        /// Publishes the owning row's frame in editor-viewport coordinates so
        /// `EditorView` can position the slash menu above the table. Publishing
        /// is deferred because this runs from update/layout passes.
        private func scheduleSlashMenuAnchorUpdate() {
            guard !slashAnchorUpdateScheduled else { return }
            slashAnchorUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.slashAnchorUpdateScheduled = false
                    self.updateSlashMenuAnchor()
                }
            }
        }

        private func updateSlashMenuAnchor() {
            guard let menu = viewModel.slashMenu else {
                if slashAnchor.frame != nil {
                    slashAnchor.frame = nil
                }
                return
            }
            guard let index = rowIndexByBlockID[menu.blockID],
                  let tableView,
                  let clipView = scrollView?.contentView,
                  rows.indices.contains(index) else {
                return
            }
            // Row geometry in the table plus the scroll offset gives the same
            // viewport coordinates the old per-row overlay measured.
            let rowRect = tableView.rect(ofRow: index)
            let origin = clipView.bounds.origin
            let contentWidth = min(
                max(tableView.bounds.width - 32, 0),
                appliedEditorWidth
            )
            let inset = (tableView.bounds.width - contentWidth - 32) / 2 + 16
            let frame = CGRect(
                x: inset - origin.x,
                y: rowRect.minY - origin.y,
                width: max(contentWidth - 66, 0),
                height: rowRect.height
            )
            if slashAnchor.frame != frame {
                slashAnchor.frame = frame
            }
        }

        // MARK: Heights

        /// Re-installed on every update so a recreated representable always
        /// owns the hook. The weak capture keeps a retired coordinator inert.
        private func installHeightHook() {
            BlockTextContainerView.onHeightChange = { [weak self] blockID, _ in
                self?.rowHeightChanged(blockID: blockID)
            }
        }

        private func rowHeightChanged(rowID: String, height: CGFloat) {
            if let last = reportedHeights[rowID], abs(last - height) <= 0.5 {
                return
            }
            reportedHeights[rowID] = height
            guard let index = rowIndexByID[rowID] else { return }
            scheduleHeightNote(IndexSet(integer: index))
        }

        private func rowHeightChanged(blockID: UUID) {
            guard let index = rowIndexByBlockID[blockID] else { return }
            scheduleHeightNote(IndexSet(integer: index))
        }

        private func scheduleHeightNote(_ indexes: IndexSet) {
            guard !indexes.isEmpty else { return }
            pendingHeightRows.formUnion(indexes)
            guard !heightFlushScheduled else { return }
            heightFlushScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.heightFlushScheduled = false
                    let pending = self.pendingHeightRows
                    self.pendingHeightRows = IndexSet()
                    guard !pending.isEmpty, let tableView = self.tableView else { return }
                    let valid = pending.filteredIndexSet { $0 >= 0 && $0 < self.rows.count }
                    guard !valid.isEmpty else { return }
                    tableView.noteHeightOfRows(withIndexesChanged: valid)
                    tableView.layoutSubtreeIfNeeded()
                    self.scheduleSlashMenuAnchorUpdate()
                }
            }
        }

        // MARK: Scrolling

        private func scrollClip(toY y: CGFloat) {
            guard let scrollView, let tableView else { return }
            let clipView = scrollView.contentView
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            let target = min(max(0, y), maxY)
            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: target))
            scrollView.reflectScrolledClipView(clipView)
        }

        private func performScrollToRow(_ index: Int) {
            guard let tableView, rows.indices.contains(index) else { return }
            tableView.layoutSubtreeIfNeeded()
            tableView.scrollRowToVisible(index)
            _ = tableView.rowView(atRow: index, makeIfNecessary: true)
            tableView.layoutSubtreeIfNeeded()
        }

        private func scrollToRow(_ index: Int, chasing: Bool) {
            let delays: [TimeInterval] = chasing ? [0, 0.05, 0.15, 0.3] : [0]
            for (offset, delay) in delays.enumerated() {
                if offset == 0 {
                    performScrollToRow(index)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        MainActor.assumeIsolated {
                            self?.performScrollToRow(index)
                        }
                    }
                }
            }
        }

        private func scrollToBlock(_ blockID: UUID) {
            guard let index = rowIndexByBlockID[blockID] else { return }
            scrollToRow(index, chasing: true)
        }

        private func scrollToBottom(chasing: Bool) {
            let delays: [TimeInterval] = chasing ? [0, 0.05, 0.15, 0.3, 0.5] : [0]
            for (offset, delay) in delays.enumerated() {
                if offset == 0 {
                    performScrollToBottom()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        MainActor.assumeIsolated {
                            self?.performScrollToBottom()
                        }
                    }
                }
            }
        }

        private func performScrollToBottom() {
            guard let tableView, !rows.isEmpty else { return }
            let last = rows.count - 1
            tableView.layoutSubtreeIfNeeded()
            tableView.scrollRowToVisible(last)
            _ = tableView.rowView(atRow: last, makeIfNecessary: true)
            tableView.layoutSubtreeIfNeeded()
            guard let clipView = scrollView?.contentView else { return }
            let rowRect = tableView.rect(ofRow: last)
            let desired = rowRect.maxY - clipView.bounds.height
            scrollClip(toY: desired)
        }

        private func scheduleFocusRetry(for request: FocusRequest) {
            if focusRetryBlockID != request.blockID {
                focusRetryBlockID = request.blockID
                focusRetryCount = 0
            }
            guard focusRetryCount < 2 else { return }
            focusRetryCount += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self,
                          self.viewModel.focusRequest?.token == request.token else {
                        return
                    }
                    // The row was realized after the text view tried to take
                    // focus. Ask again with a fresh token so the row's root
                    // view updates and the text view can retry.
                    self.lastFocusToken = nil
                    self.viewModel.requestFocus(
                        request.blockID,
                        selection: request.selection
                    )
                }
            }
        }

        private func captureScrollAnchor() -> (id: String, offset: CGFloat)? {
            guard let tableView, let clipView = scrollView?.contentView else { return nil }
            let visible = tableView.rows(in: clipView.bounds)
            guard visible.length > 0, rows.indices.contains(visible.location) else {
                return nil
            }
            let rowRect = tableView.rect(ofRow: visible.location)
            return (rows[visible.location].id, rowRect.minY - clipView.bounds.minY)
        }

        private func restoreScrollAnchor(_ anchor: (id: String, offset: CGFloat)?) {
            guard let tableView else { return }
            guard let anchor else {
                scrollClip(toY: 0)
                return
            }
            guard let index = rowIndexByID[anchor.id] else {
                scrollClip(toY: 0)
                return
            }
            tableView.layoutSubtreeIfNeeded()
            let rowRect = tableView.rect(ofRow: index)
            scrollClip(toY: rowRect.minY - anchor.offset)
        }

        // MARK: Resize

        func scrollViewWidthChanged(_ width: CGFloat) {
            guard let tableView else { return }
            tableView.sizeLastColumnToFit()
            // The initial pass only establishes the column width; the rows are
            // created at that width and schedule their own heights.
            let isInitialPass = !didApplyInitialWidth
            didApplyInitialWidth = true
            guard !isInitialPass else { return }
            debounceAllRowHeights()
        }

        /// Width changes reflow every block. Rather than measuring the whole
        /// document on every live-resize frame, wait until the width settles.
        private func debounceAllRowHeights() {
            allHeightsDebounce?.cancel()
            guard tableView != nil else { return }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let tableView = self.tableView else { return }
                    tableView.noteHeightOfRows(withIndexesChanged: self.allRowIndexes)
                    self.scheduleSlashMenuAnchorUpdate()
                }
            }
            allHeightsDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }
    }
}

private final class EditorNSTableView: NSTableView {
    /// Let clicks reach the text views and controls hosted in the rows instead
    /// of being consumed as row selection.
    override func validateProposedFirstResponder(
        _ responder: NSResponder,
        for event: NSEvent?
    ) -> Bool {
        true
    }
}

private final class EditorTableScrollView: NSScrollView {
    var onWidthChange: ((CGFloat) -> Void)?
    private var lastWidth: CGFloat = 0

    override func layout() {
        super.layout()
        let width = contentView.bounds.width
        guard width > 0, abs(width - lastWidth) > 0.5 else { return }
        lastWidth = width
        onWidthChange?(width)
    }
}

private final class EditorHostingCell: NSTableCellView {
    let hostingView: NSHostingView<EditorRowContent>

    init(identifier: NSUserInterfaceItemIdentifier, rootView: EditorRowContent) {
        hostingView = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        hostingView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostingView.wantsLayer = true
        hostingView.clipsToBounds = false
        hostingView.layer?.masksToBounds = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// The row's position inside the editor viewport, published by the table so the
/// editor-level slash menu can anchor itself.
@MainActor
private final class SlashMenuAnchorState: ObservableObject {
    @Published var frame: CGRect?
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
                    updateMarquee(to: windowPoint, in: window)
                } else if current != anchor || shouldStartImmediately(at: windowPoint) {
                    isBlockDragging = true
                    lastDragBlockID = current
                    if let textView = window.firstResponder as? NSTextView {
                        textView.setSelectedRange(NSRange(location: 0, length: 0))
                    }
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

/// The editor viewport's size. Table rows are hosted in their own
/// `NSHostingView`s and do not inherit the editor's environment, so
/// `EditorRowContent` passes this value through explicitly to any
/// viewport-dependent row content.
private struct EditorViewportSizeKey: EnvironmentKey {
    static let defaultValue: CGSize = .zero
}

extension EnvironmentValues {
    var editorViewportSize: CGSize {
        get { self[EditorViewportSizeKey.self] }
        set { self[EditorViewportSizeKey.self] = newValue }
    }
}
