import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

struct FocusRequest: Equatable {
    let blockID: UUID
    let token: UUID
    let selection: Int?
}

struct SlashMenuState: Equatable {
    var blockID: UUID
    var range: NSRange
    var query: String
    var selectedIndex: Int
}

enum DropTarget: Equatable {
    case before(UUID)
    case end
}

enum SaveState {
    case saved
    case saving
    case error
}

/// A block that is currently visible in the editor, together with the number
/// its row shows when it belongs to a numbered list.
struct VisibleRow: Identifiable {
    let id: UUID
    let block: Block
    let listNumber: Int?
}

/// Memoized outcome of `ProjectStore.findFile(named:)`, which walks the whole
/// project. `.missing` is cached too so absent files don't re-enumerate.
private enum CachedFileLookup {
    case found(URL)
    case missing
}

/// Serializes note writes against title renames. Title commits rename files on
/// the main actor while a background write may still be landing.
private let editorWriteLock = NSLock()

@MainActor
@Observable
final class EditorViewModel {
    private(set) var note: Note
    var focusedBlockID: UUID?
    var focusRequest: FocusRequest?
    var slashMenu: SlashMenuState?
    var dropTarget: DropTarget?
    private(set) var selectedBlockIDs: Set<UUID> = []
    var titleFocusRequest: UUID?
    var isSidebarVisible = true
    var isQuickOpenPresented = false
    private(set) var saveState: SaveState = .saved

    private(set) var projectURL: URL?
    private(set) var projectFiles: [ProjectFile] = []
    private(set) var selectedFileID: String?
    private(set) var currentFileURL: URL?
    var presentedAsset: ProjectFile?
    private(set) var navigationStack: [ProjectFile] = []

    var canGoBack: Bool {
        !navigationStack.isEmpty
    }

    let store: NoteStore

    private var projectStore: ProjectStore?
    private var hasUnsavedChanges = false
    private var lastFocusedBlockID: UUID?
    private var blockSelectionAnchorID: UUID?
    private var blockSelectionHeadID: UUID?
    private var saveTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private var saveGeneration = 0
    private var pendingTitleDraft: String?
    private var lastProjectFilesRefresh: Date?
    private var terminationObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var isApplyingUndo = false

    /// Installed by the focused block's coordinator so persistence and model
    /// mutations can publish debounced typing before they read the note.
    /// Not observed: assigning a closure must never invalidate SwiftUI views.
    @ObservationIgnored var pendingTextFlush: (() -> Void)?
    @ObservationIgnored private var pendingTextFlushToken: UUID?

    /// Bumped by `noteDidChange()` at every `note` mutation. Caches below are
    /// rebuilt lazily when it no longer matches, so a keystroke never pays for
    /// work it doesn't need. Deliberately observed: views that read the caches
    /// read this counter, so they stay subscribed to document changes even on
    /// a cache hit.
    private var documentRevision = 0
    @ObservationIgnored private var documentCache: DocumentCache?
    @ObservationIgnored private var imageLookupCache: [String: CachedFileLookup] = [:]

    private struct DocumentCache {
        let revision: Int
        let rows: [VisibleRow]
        let blocksByID: [UUID: Block]
        let listNumbersByID: [UUID: Int]
    }

    private static let imageLookupCacheLimit = 512
    private static let lastProjectPathKey = "Luminotes.lastProjectPath"
    private static let lastSelectedPathKey = "Luminotes.lastSelectedPath"
    private static let attachmentFoldersKey = "Luminotes.attachmentFolders"

    init(store: NoteStore = NoteStore()) {
        self.store = store

        if let loaded = store.load() {
            note = loaded
        } else {
            note = .welcome
            try? store.save(note)
        }

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            _ = MainActor.assumeIsolated {
                self?.saveNowAndWait()
            }
        }

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshProjectFilesAfterActivation()
            }
        }

        restoreLastProject()
    }

    isolated deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
        saveTask?.cancel()
        writeTask?.cancel()
    }

    // MARK: - Project presentation

    var isProjectOpen: Bool {
        projectURL != nil
    }

    var projectName: String {
        projectURL?.lastPathComponent ?? "Luminotes"
    }

    var currentFileName: String {
        currentFileURL?.lastPathComponent ?? ""
    }

    var currentRelativePath: String {
        selectedFileID ?? ""
    }

    /// Optional project-relative folder for imported PDFs and images. An empty
    /// value keeps the default `Assets` folder beside each note.
    var attachmentFolder: String {
        guard let projectURL else { return "" }
        let folders = UserDefaults.standard.dictionary(
            forKey: Self.attachmentFoldersKey
        ) as? [String: String] ?? [:]
        return folders[projectURL.standardizedFileURL.path] ?? ""
    }

    func setAttachmentFolder(_ folder: String) {
        guard let projectURL else { return }
        var folders = UserDefaults.standard.dictionary(
            forKey: Self.attachmentFoldersKey
        ) as? [String: String] ?? [:]
        let key = projectURL.standardizedFileURL.path
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            folders.removeValue(forKey: key)
        } else {
            folders[key] = trimmed
        }
        UserDefaults.standard.set(folders, forKey: Self.attachmentFoldersKey)
    }

    // MARK: - Presentation

    var visibleBlocks: [Block] {
        documentCacheSnapshot.rows.map(\.block)
    }

    /// Visible rows plus their list numbers, resolved in the same single pass.
    /// `EditorView` iterates these so each row doesn't look up its number.
    var visibleRows: [VisibleRow] {
        documentCacheSnapshot.rows
    }

    func listNumber(for block: Block) -> Int? {
        guard block.type == .numberedList else { return nil }
        return documentCacheSnapshot.listNumbersByID[block.id]
    }

    /// Derived rows, table-cell blocks, and list numbers for the current note.
    /// Rebuilt at most once per document revision. The cache itself is not
    /// observed; reading `documentRevision` above keeps views subscribed.
    private var documentCacheSnapshot: DocumentCache {
        if let cached = documentCache, cached.revision == documentRevision {
            return cached
        }
        let cache = buildDocumentCache()
        documentCache = cache
        return cache
    }

    private func buildDocumentCache() -> DocumentCache {
        var rows: [VisibleRow] = []
        rows.reserveCapacity(note.blocks.count)
        var blocksByID: [UUID: Block] = [:]
        blocksByID.reserveCapacity(note.blocks.count)
        var listNumbersByID: [UUID: Int] = [:]
        // Numbering per indent level. Mirrors the old backwards walk: deeper
        // blocks are skipped, a shallower block ends the list, and a block of
        // another type at the same indent starts over.
        var listCounters: [Int: Int] = [:]
        var hiddenBelowIndent: Int?

        for block in note.blocks {
            blocksByID[block.id] = block

            if listCounters.contains(where: { $0.key > block.indent }) {
                listCounters = listCounters.filter { $0.key <= block.indent }
            }

            let number: Int?
            if block.type == .numberedList {
                let next = (listCounters[block.indent] ?? 0) + 1
                listCounters[block.indent] = next
                listNumbersByID[block.id] = next
                number = next
            } else {
                listCounters[block.indent] = nil
                number = nil
            }

            if let hidden = hiddenBelowIndent {
                if block.indent > hidden {
                    continue
                } else {
                    hiddenBelowIndent = nil
                }
            }

            rows.append(VisibleRow(id: block.id, block: block, listNumber: number))

            if block.type == .toggle && block.collapsed {
                hiddenBelowIndent = block.indent
            }
        }

        return DocumentCache(
            revision: documentRevision,
            rows: rows,
            blocksByID: blocksByID,
            listNumbersByID: listNumbersByID
        )
    }

    private func noteDidChange() {
        documentRevision &+= 1
    }

    var commandTargetBlockID: UUID? {
        focusedBlockID ?? lastFocusedBlockID ?? note.blocks.last?.id
    }

    // MARK: - Pending text

    func installPendingTextFlush(token: UUID, _ flush: @escaping () -> Void) {
        pendingTextFlushToken = token
        pendingTextFlush = flush
    }

    func clearPendingTextFlush(token: UUID) {
        guard pendingTextFlushToken == token else { return }
        pendingTextFlushToken = nil
        pendingTextFlush = nil
    }

    /// Publishes debounced keystrokes, if any. The coordinator clears its
    /// pending value before publishing, so repeated or nested calls are no-ops
    /// and cannot recurse through `scheduleSave`.
    private func flushPendingEditorText() {
        pendingTextFlush?()
    }

    // MARK: - Persistence

    func saveNow() {
        flushPendingEditorText()
        saveTask?.cancel()
        saveTask = nil
        if flushPendingTitleDraft() {
            return
        }
        saveTask?.cancel()
        saveTask = nil
        guard hasUnsavedChanges else {
            saveState = .saved
            return
        }
        var snapshot = note
        snapshot.updatedAt = Date()
        persist(note: snapshot, fileURL: currentFileURL, projectURL: projectURL)
    }

    /// Final save on quit. Writes synchronously because the process may exit
    /// before a detached write gets a chance to run.
    private func saveNowAndWait() {
        flushPendingEditorText()
        saveTask?.cancel()
        saveTask = nil
        _ = flushPendingTitleDraft()
        saveTask?.cancel()
        saveTask = nil

        guard hasUnsavedChanges else { return }
        var snapshot = note
        snapshot.updatedAt = Date()

        if projectURL != nil {
            guard let projectStore, let fileURL = currentFileURL else { return }
            do {
                let markdown = MarkdownCodec.body(for: snapshot)
                _ = try writeProjectMarkdown(markdown, to: fileURL, using: projectStore)
                if contentMatches(snapshot) {
                    hasUnsavedChanges = false
                }
                saveState = .saved
            } catch {
                NSLog("Luminotes: could not save project file: \(error)")
                saveState = .error
            }
        } else {
            do {
                try store.save(snapshot)
                if contentMatches(snapshot) {
                    hasUnsavedChanges = false
                }
                saveState = .saved
            } catch {
                NSLog("Luminotes: could not save note: \(error)")
                saveState = .error
            }
        }
    }

    private func scheduleSave() {
        // Fold in any debounced typing before snapshotting the note. The
        // coordinator clears its pending text before publishing, so the
        // `updateText` → `scheduleSave` call this can trigger sees nothing to
        // flush and simply cancels/reschedules the same debounce.
        flushPendingEditorText()
        if saveState != .saving {
            saveState = .saving
        }
        let snapshot = note
        let fileURL = currentFileURL
        let projectURL = projectURL
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self else { return }
            self.persist(note: snapshot, fileURL: fileURL, projectURL: projectURL)
        }
    }

    private func persist(note snapshot: Note, fileURL: URL?, projectURL: URL?) {
        saveGeneration += 1
        let generation = saveGeneration

        if projectURL != nil {
            guard let fileURL, let projectStore else {
                return
            }
            guard currentFileURL?.standardizedFileURL == fileURL.standardizedFileURL else {
                return
            }

            // Writes are chained so an older snapshot can never finish after a
            // newer one. The UI state is applied back on the main actor.
            let previousWrite = writeTask
            writeTask = Task.detached(priority: .userInitiated) { [weak self] in
                await previousWrite?.value
                do {
                    let markdown = MarkdownCodec.body(for: snapshot)
                    let wrote = try self?.writeProjectMarkdown(
                        markdown,
                        to: fileURL,
                        using: projectStore
                    ) ?? false
                    guard wrote else { return }
                    await self?.finishProjectSave(
                        snapshot: snapshot,
                        fileURL: fileURL,
                        generation: generation
                    )
                } catch {
                    NSLog("Luminotes: could not save project file: \(error)")
                    await self?.failProjectSave(fileURL: fileURL, generation: generation)
                }
            }
        } else if projectURL == nil {
            let store = self.store
            let previousWrite = writeTask
            writeTask = Task.detached(priority: .userInitiated) { [weak self] in
                await previousWrite?.value
                do {
                    try store.save(snapshot)
                    await self?.finishNoteSave(snapshot: snapshot, generation: generation)
                } catch {
                    NSLog("Luminotes: could not save note: \(error)")
                    await self?.failSave(generation: generation)
                }
            }
        }
    }

    /// Writes markdown on the calling thread while holding the rename lock.
    /// Returns false when the note was renamed away before the write landed.
    nonisolated private func writeProjectMarkdown(
        _ markdown: String,
        to fileURL: URL,
        using projectStore: ProjectStore
    ) throws -> Bool {
        editorWriteLock.lock()
        defer { editorWriteLock.unlock() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }
        try projectStore.writeMarkdown(markdown, to: fileURL)
        return true
    }

    nonisolated private func renameProjectNote(
        at fileURL: URL,
        to title: String,
        using projectStore: ProjectStore
    ) throws -> URL {
        editorWriteLock.lock()
        defer { editorWriteLock.unlock() }
        return try projectStore.renameNote(at: fileURL, to: title)
    }

    private func finishProjectSave(snapshot: Note, fileURL: URL, generation: Int) {
        guard generation == saveGeneration,
              currentFileURL?.standardizedFileURL == fileURL.standardizedFileURL else {
            return
        }
        if currentFileURL != fileURL {
            currentFileURL = fileURL
        }
        if contentMatches(snapshot) {
            hasUnsavedChanges = false
            if saveState != .saved {
                saveState = .saved
            }
        }
    }

    private func failProjectSave(fileURL: URL, generation: Int) {
        guard generation == saveGeneration,
              currentFileURL?.standardizedFileURL == fileURL.standardizedFileURL else {
            return
        }
        if saveState != .error {
            saveState = .error
        }
    }

    private func finishNoteSave(snapshot: Note, generation: Int) {
        guard generation == saveGeneration else { return }
        if contentMatches(snapshot) {
            hasUnsavedChanges = false
            if saveState != .saved {
                saveState = .saved
            }
        }
    }

    private func failSave(generation: Int) {
        guard generation == saveGeneration else { return }
        if saveState != .error {
            saveState = .error
        }
    }

    private func contentMatches(_ snapshot: Note) -> Bool {
        note.title == snapshot.title &&
            note.blocks == snapshot.blocks &&
            note.frontmatter == snapshot.frontmatter
    }

    private func mutateNote(
        save: Bool = true,
        undoable: Bool = true,
        actionName: String = "Edit",
        _ body: (inout Note) -> Void
    ) {
        // Structural mutations and their undo snapshots must include keystrokes
        // the editor is still holding back, otherwise undoing a toggle would
        // also throw away everything typed since the last flush.
        flushPendingEditorText()
        let before = note
        var copy = note
        body(&copy)

        guard copy.title != before.title ||
            copy.blocks != before.blocks ||
            copy.frontmatter != before.frontmatter else {
            return
        }

        copy.updatedAt = Date()
        note = copy
        noteDidChange()

        if undoable, !isApplyingUndo {
            registerUndo(snapshot: before, actionName: actionName)
        }

        if save {
            hasUnsavedChanges = true
            scheduleSave()
        }
    }

    private var currentUndoManager: UndoManager? {
        if let manager = NSApp.keyWindow?.firstResponder?.undoManager {
            return manager
        }
        return NSApp.keyWindow?.undoManager ?? NSApp.mainWindow?.undoManager
    }

    private func registerUndo(snapshot: Note, actionName: String) {
        guard let undoManager = currentUndoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            target.restoreSnapshot(snapshot, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    private func restoreSnapshot(_ snapshot: Note, actionName: String) {
        flushPendingEditorText()
        let current = note
        var restored = snapshot
        restored.updatedAt = Date()

        isApplyingUndo = true
        note = restored
        noteDidChange()
        isApplyingUndo = false

        hasUnsavedChanges = true
        scheduleSave()

        if let focusedBlockID,
           !restored.blocks.contains(where: { $0.id == focusedBlockID }) {
            self.focusedBlockID = nil
            focusRequest = nil
        }
        clearBlockSelection()

        currentUndoManager?.registerUndo(withTarget: self) { target in
            target.restoreSnapshot(current, actionName: actionName)
        }
        currentUndoManager?.setActionName(actionName)
    }

    // MARK: - Text and titles

    func setTitle(_ title: String) {
        guard title != note.title else { return }
        mutateNote(undoable: false) { $0.title = title }
    }

    /// Records the title the editor is currently showing without mutating the
    /// note, so it can be committed before leaving the note.
    func updateTitleDraft(_ draft: String) {
        pendingTitleDraft = draft
    }

    /// Commits a title draft held by the view model. Returns true when the
    /// file was renamed and a save was queued.
    @discardableResult
    private func flushPendingTitleDraft() -> Bool {
        guard let draft = pendingTitleDraft else { return false }
        pendingTitleDraft = nil
        return commitTitle(draft)
    }

    /// Applies a committed title. In project mode the note's file is renamed
    /// only when the title is committed, never during autosave.
    @discardableResult
    func commitTitle(_ title: String) -> Bool {
        flushPendingEditorText()
        if title != note.title {
            mutateNote(undoable: false) { $0.title = title }
        }

        guard let projectStore, let fileURL = currentFileURL else { return false }

        let sanitizedTitle = ProjectStore.sanitizedFilename(title)
        let currentStem = fileURL.deletingPathExtension().lastPathComponent
        guard !sanitizedTitle.isEmpty, sanitizedTitle != currentStem else { return false }

        do {
            let targetURL = try renameProjectNote(
                at: fileURL,
                to: sanitizedTitle,
                using: projectStore
            )
            let finalTitle = targetURL.deletingPathExtension().lastPathComponent

            // Adopt the name the file actually received, including any
            // collision suffix ("Note 2").
            if note.title != finalTitle {
                note.title = finalTitle
                noteDidChange()
            }
            currentFileURL = targetURL
            refreshProjectFiles()
            UserDefaults.standard.set(selectedFileID, forKey: Self.lastSelectedPathKey)

            saveTask?.cancel()
            saveTask = nil
            var snapshot = note
            snapshot.updatedAt = Date()
            persist(note: snapshot, fileURL: targetURL, projectURL: projectURL)
            return true
        } catch {
            NSLog("Luminotes: could not rename project file: \(error)")
            saveState = .error
            return false
        }
    }

    func updateText(_ blockID: UUID, text: RichText) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }),
              note.blocks[index].text != text else {
            return
        }

        // Per-keystroke fast path: swap the one changed block in place instead
        // of copying the note and deep-comparing every block and rich-text
        // run. Title and frontmatter are untouched, and text edits stay
        // non-undoable exactly as before.
        note.blocks[index].text = text
        note.updatedAt = Date()
        noteDidChange()

        hasUnsavedChanges = true
        scheduleSave()
    }

    func toggleTodo(_ blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        mutateNote { $0.blocks[index].checked.toggle() }
    }

    func toggleCollapsed(_ blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        mutateNote { $0.blocks[index].collapsed.toggle() }
    }

    func setCodeLanguage(_ blockID: UUID, language: String) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        mutateNote { $0.blocks[index].codeLanguage = language }
    }

    // MARK: - Focus

    func focusChanged(to blockID: UUID?) {
        if focusedBlockID != blockID {
            focusedBlockID = blockID
        }
        if let blockID {
            lastFocusedBlockID = blockID
            if slashMenu?.blockID != blockID {
                slashMenu = nil
            }
        }
    }

    func requestFocus(_ blockID: UUID, selection: Int? = nil) {
        focusRequest = FocusRequest(blockID: blockID, token: UUID(), selection: selection)
    }

    func consumeFocusRequest(_ token: UUID) {
        guard focusRequest?.token == token else { return }
        focusRequest = nil
    }

    func focusFirstBlock() {
        guard let first = note.blocks.first(where: { $0.type.isFocusableForNavigation }) else { return }
        requestFocus(first.id, selection: 0)
    }

    func focusTitle() {
        titleFocusRequest = UUID()
    }

    func toggleSidebar() {
        isSidebarVisible.toggle()
    }

    func focusPrevious(from blockID: UUID) {
        flushPendingEditorText()
        let visible = visibleBlocks
        guard let index = visible.firstIndex(where: { $0.id == blockID }) else { return }
        for candidate in visible[..<index].reversed() where candidate.type.isFocusableForNavigation {
            requestFocus(candidate.id, selection: candidate.text.utf16Count)
            return
        }
    }

    func focusNext(from blockID: UUID) {
        flushPendingEditorText()
        let visible = visibleBlocks
        guard let index = visible.firstIndex(where: { $0.id == blockID }) else { return }
        for candidate in visible[(index + 1)...] where candidate.type.isFocusableForNavigation {
            requestFocus(candidate.id, selection: 0)
            return
        }
    }

    // MARK: - Block creation and transformation

    @discardableResult
    func insertBlock(after blockID: UUID, type: BlockType) -> UUID? {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return nil }
        let indent = note.blocks[index].indent
        let newBlock = Block.make(type, indent: indent)

        mutateNote(actionName: "Insert Block") { $0.blocks.insert(newBlock, at: index + 1) }

        if type == .divider {
            return insertParagraph(after: newBlock.id)
        }

        if type.isFocusableForNavigation {
            requestFocus(newBlock.id, selection: 0)
        }
        return newBlock.id
    }

    @discardableResult
    func insertParagraph(after blockID: UUID) -> UUID? {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return nil }
        let indent = note.blocks[index].indent
        let newBlock = Block.make(.paragraph, indent: indent)
        mutateNote(actionName: "Insert Block") { $0.blocks.insert(newBlock, at: index + 1) }
        requestFocus(newBlock.id, selection: 0)
        return newBlock.id
    }

    func appendParagraph() {
        flushPendingEditorText()
        if let last = note.blocks.last, last.type == .paragraph, last.text.isEmpty {
            requestFocus(last.id, selection: 0)
            return
        }
        guard let last = note.blocks.last else {
            let block = Block()
            mutateNote { $0.blocks = [block] }
            requestFocus(block.id, selection: 0)
            return
        }
        _ = insertParagraph(after: last.id)
    }

    func turnInto(_ blockID: UUID, type: BlockType) {
        flushPendingEditorText()
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        let block = note.blocks[index]

        if type == .divider {
            mutateNote { note in
                note.blocks[index].type = .divider
                note.blocks[index].text = .empty
                note.blocks[index].table = nil
                note.blocks[index].imageAsset = nil
                note.blocks[index].imagePath = nil
                note.blocks[index].checked = false
                note.blocks[index].collapsed = false
            }
            _ = insertParagraph(after: blockID)
            return
        }

        if type == .table {
            var table = block.table ?? TableData()
            if let first = table.rows.first, first.allSatisfy({ $0.isEmpty }), !block.text.isEmpty {
                table.rows[0][0] = block.text.plainText
            }
            mutateNote { note in
                note.blocks[index].type = .table
                note.blocks[index].table = table
                note.blocks[index].text = .empty
                note.blocks[index].checked = false
                note.blocks[index].collapsed = false
            }
            return
        }

        mutateNote { note in
            note.blocks[index].type = type
            note.blocks[index].checked = type == .todo ? note.blocks[index].checked : false
            note.blocks[index].collapsed = type == .toggle ? note.blocks[index].collapsed : false
            if type == .callout, note.blocks[index].calloutIcon.isEmpty {
                note.blocks[index].calloutIcon = "💡"
            }
            if type != .code {
                note.blocks[index].codeLanguage = ""
            }
            note.blocks[index].imageAsset = nil
            note.blocks[index].imagePath = nil
            note.blocks[index].databasePath = nil
            note.blocks[index].databaseViewID = nil
            if type != .table {
                note.blocks[index].table = nil
            }
        }

        if type.isFocusableForNavigation {
            requestFocus(blockID, selection: block.text.utf16Count)
        }
    }

    func turnFocusedBlock(into type: BlockType) {
        guard let blockID = commandTargetBlockID else { return }
        turnInto(blockID, type: type)
    }

    func handleEnter(_ blockID: UUID, before: RichText, after: RichText) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        let block = note.blocks[index]

        if block.type.isList, before.isEmpty, after.isEmpty {
            mutateNote { note in
                note.blocks[index].type = .paragraph
                note.blocks[index].checked = false
            }
            requestFocus(blockID, selection: 0)
            return
        }

        var newType: BlockType = .paragraph
        var newIndent = block.indent

        switch block.type {
        case .bulletedList, .numberedList, .todo:
            newType = block.type
        case .toggle:
            newIndent = min(block.indent + 1, 8)
        case .heading1, .heading2, .heading3, .heading4, .heading5, .heading6, .quote, .callout:
            newType = .paragraph
        default:
            newType = .paragraph
        }

        var newBlock = Block.make(newType, indent: newIndent)
        newBlock.text = after
        newBlock.checked = false
        newBlock.collapsed = false

        mutateNote { note in
            note.blocks[index].text = before
            if note.blocks[index].type == .toggle {
                note.blocks[index].collapsed = false
            }
            note.blocks.insert(newBlock, at: index + 1)
        }

        requestFocus(newBlock.id, selection: 0)
    }

    /// Returns true when the key press was consumed.
    @discardableResult
    func handleBackspaceAtStart(_ blockID: UUID) -> Bool {
        flushPendingEditorText()
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        let block = note.blocks[index]

        if !block.text.isEmpty {
            if block.indent > 0 {
                mutateNote { $0.blocks[index].indent -= 1 }
                return true
            }

            if index > 0 {
                let previous = note.blocks[index - 1]
                if previous.type.hasTextEditor, previous.type != .table {
                    let caret = previous.text.utf16Count
                    mutateNote { note in
                        note.blocks[index - 1].text.append(block.text)
                        note.blocks.remove(at: index)
                    }
                    requestFocus(previous.id, selection: caret)
                    return true
                }
            }

            if block.type != .paragraph {
                mutateNote { note in
                    note.blocks[index].type = .paragraph
                    note.blocks[index].checked = false
                    note.blocks[index].collapsed = false
                }
                requestFocus(blockID, selection: 0)
                return true
            }

            return true
        }

        if block.type != .paragraph {
            mutateNote { note in
                note.blocks[index].type = .paragraph
                note.blocks[index].checked = false
                note.blocks[index].collapsed = false
            }
            requestFocus(blockID, selection: 0)
            return true
        }

        if block.indent > 0 {
            mutateNote { $0.blocks[index].indent -= 1 }
            return true
        }

        guard index > 0 else { return true }

        let previous = note.blocks[index - 1]
        mutateNote { $0.blocks.remove(at: index) }

        if previous.type.isFocusableForNavigation {
            requestFocus(previous.id, selection: previous.text.utf16Count)
        } else {
            let visible = visibleBlocks
            if let fallback = visible.last(where: { $0.type.isFocusableForNavigation }) {
                requestFocus(fallback.id, selection: fallback.text.utf16Count)
            }
        }

        return true
    }

    func indentBlock(_ blockID: UUID, delta: Int) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        let newIndent = max(0, min(note.blocks[index].indent + delta, 8))
        guard newIndent != note.blocks[index].indent else { return }
        mutateNote { $0.blocks[index].indent = newIndent }
    }

    func moveBlock(_ blockID: UUID, before targetID: UUID) {
        guard blockID != targetID,
              let sourceIndex = note.blocks.firstIndex(where: { $0.id == blockID }),
              let targetIndex = note.blocks.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        mutateNote(actionName: "Move Block") { note in
            let block = note.blocks.remove(at: sourceIndex)
            let insertionIndex = sourceIndex < targetIndex ? targetIndex - 1 : targetIndex
            note.blocks.insert(block, at: insertionIndex)
        }
    }

    func moveBlockToEnd(_ blockID: UUID) {
        guard let sourceIndex = note.blocks.firstIndex(where: { $0.id == blockID }),
              sourceIndex < note.blocks.count - 1 else {
            return
        }
        mutateNote { note in
            let block = note.blocks.remove(at: sourceIndex)
            note.blocks.append(block)
        }
    }

    func moveBlockBy(_ blockID: UUID, offset: Int) {
        let visible = visibleBlocks
        guard let visibleIndex = visible.firstIndex(where: { $0.id == blockID }) else { return }
        let targetVisibleIndex = visibleIndex + offset
        guard visible.indices.contains(targetVisibleIndex) else { return }
        let target = visible[targetVisibleIndex]

        if offset < 0 {
            moveBlock(blockID, before: target.id)
        } else if targetVisibleIndex + 1 < visible.count {
            moveBlock(blockID, before: visible[targetVisibleIndex + 1].id)
        } else {
            moveBlockToEnd(blockID)
        }
    }

    func duplicateBlock(_ blockID: UUID) {
        flushPendingEditorText()
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        var copy = note.blocks[index]
        copy.id = UUID()
        copy.collapsed = false
        mutateNote(actionName: "Duplicate Block") { $0.blocks.insert(copy, at: index + 1) }
        if copy.type.isFocusableForNavigation {
            requestFocus(copy.id, selection: copy.text.utf16Count)
        }
    }

    func deleteBlock(_ blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        let visible = visibleBlocks
        let visibleIndex = visible.firstIndex(where: { $0.id == blockID })

        mutateNote(actionName: "Delete Block") { $0.blocks.remove(at: index) }

        if note.blocks.isEmpty {
            let block = Block()
            mutateNote { $0.blocks = [block] }
            requestFocus(block.id, selection: 0)
            return
        }

        if let visibleIndex {
            if visibleIndex < visible.count - 1 {
                let next = visible[visibleIndex + 1]
                if next.type.isFocusableForNavigation {
                    requestFocus(next.id, selection: 0)
                }
            } else if visibleIndex > 0 {
                let previous = visible[visibleIndex - 1]
                if previous.type.isFocusableForNavigation {
                    requestFocus(previous.id, selection: previous.text.utf16Count)
                }
            }
        }
    }

    // MARK: - Multi-block selection

    func isBlockSelected(_ blockID: UUID) -> Bool {
        selectedBlockIDs.contains(blockID)
    }

    func beginBlockSelection(anchor: UUID, head: UUID) {
        blockSelectionAnchorID = anchor
        blockSelectionHeadID = head
        updateBlockSelection()
    }

    func extendBlockSelection(to head: UUID) {
        guard blockSelectionAnchorID != nil else {
            beginBlockSelection(anchor: head, head: head)
            return
        }
        guard blockSelectionHeadID != head else { return }
        blockSelectionHeadID = head
        updateBlockSelection()
    }

    func extendBlockSelectionBy(_ offset: Int) {
        guard let headID = blockSelectionHeadID ?? blockSelectionAnchorID,
              let index = note.blocks.firstIndex(where: { $0.id == headID }) else {
            return
        }
        let targetIndex = min(max(index + offset, 0), note.blocks.count - 1)
        blockSelectionHeadID = note.blocks[targetIndex].id
        updateBlockSelection()
    }

    private func updateBlockSelection() {
        guard let anchor = blockSelectionAnchorID,
              let head = blockSelectionHeadID,
              let anchorIndex = note.blocks.firstIndex(where: { $0.id == anchor }),
              let headIndex = note.blocks.firstIndex(where: { $0.id == head }) else {
            if !selectedBlockIDs.isEmpty {
                selectedBlockIDs = []
            }
            return
        }

        let range = min(anchorIndex, headIndex)...max(anchorIndex, headIndex)
        let selection = Set(note.blocks[range].map(\.id))
        if selection != selectedBlockIDs {
            selectedBlockIDs = selection
        }
    }

    func clearBlockSelection() {
        if !selectedBlockIDs.isEmpty {
            selectedBlockIDs = []
        }
        blockSelectionAnchorID = nil
        blockSelectionHeadID = nil
    }

    func selectAllBlocks() {
        guard let first = note.blocks.first, let last = note.blocks.last else { return }
        blockSelectionAnchorID = first.id
        blockSelectionHeadID = last.id
        let allIDs = Set(note.blocks.map(\.id))
        if allIDs != selectedBlockIDs {
            selectedBlockIDs = allIDs
        }
    }

    @discardableResult
    func copySelectedBlocks() -> Bool {
        flushPendingEditorText()
        let blocks = note.blocks.filter { selectedBlockIDs.contains($0.id) }
        guard !blocks.isEmpty else { return false }

        let text = MarkdownCodec.renderBlocks(blocks)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }

    func cutSelectedBlocks() {
        guard copySelectedBlocks() else { return }
        deleteSelectedBlocks()
    }

    func deleteSelectedBlocks() {
        guard !selectedBlockIDs.isEmpty else { return }

        let ids = selectedBlockIDs
        let visible = visibleBlocks
        let selectedVisibleIndices = visible.indices.filter {
            ids.contains(visible[$0].id)
        }
        let focusTarget: Block? = {
            guard let first = selectedVisibleIndices.first,
                  let last = selectedVisibleIndices.last else { return nil }
            if last + 1 < visible.count { return visible[last + 1] }
            if first > 0 { return visible[first - 1] }
            return nil
        }()

        mutateNote(actionName: "Delete Blocks") { note in
            note.blocks.removeAll { ids.contains($0.id) }
            if note.blocks.isEmpty {
                note.blocks = [Block()]
            }
        }

        clearBlockSelection()

        if let focusTarget, focusTarget.type.isFocusableForNavigation {
            requestFocus(focusTarget.id, selection: 0)
        } else if let first = note.blocks.first(where: { $0.type.isFocusableForNavigation }) {
            requestFocus(first.id, selection: 0)
        }
    }

    /// The blocks that should travel with a drag started from `blockID`.
    func dragBlockIDs(from blockID: UUID) -> [UUID] {
        if selectedBlockIDs.count > 1, selectedBlockIDs.contains(blockID) {
            return note.blocks
                .filter { selectedBlockIDs.contains($0.id) }
                .map(\.id)
        }
        return [blockID]
    }

    func moveBlocks(_ blockIDs: [UUID], before targetID: UUID?) {
        let ids = Set(blockIDs)
        guard !ids.isEmpty else { return }
        if let targetID, ids.contains(targetID) { return }

        let moved = note.blocks.filter { ids.contains($0.id) }
        guard !moved.isEmpty else { return }

        mutateNote(actionName: ids.count > 1 ? "Move Blocks" : "Move Block") { note in
            note.blocks.removeAll { ids.contains($0.id) }

            let insertionIndex: Int
            if let targetID,
               let index = note.blocks.firstIndex(where: { $0.id == targetID }) {
                insertionIndex = index
            } else {
                insertionIndex = note.blocks.count
            }
            note.blocks.insert(contentsOf: moved, at: min(insertionIndex, note.blocks.count))
        }
    }

    // MARK: - Markdown shortcuts

    /// Converts Markdown block prefixes typed at the start of a paragraph.
    /// Returns true when the block type changed.
    @discardableResult
    func handleMarkdownShortcut(_ blockID: UUID, text: RichText) -> Bool {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return false }
        guard note.blocks[index].type == .paragraph else { return false }

        let plain = text.plainText
        guard !plain.isEmpty else { return false }

        if plain == "---" || plain == "***" || plain == "___" {
            mutateNote { note in
                note.blocks[index].type = .divider
                note.blocks[index].text = .empty
                note.blocks[index].table = nil
            }
            _ = insertParagraph(after: blockID)
            return true
        }

        for (prefix, type) in Self.markdownMappings where plain.hasPrefix(prefix) {
            let range = NSRange(location: 0, length: (prefix as NSString).length)
            let remaining = text.removingUTF16Range(range)
            mutateNote { note in
                note.blocks[index].type = type
                note.blocks[index].text = remaining
                note.blocks[index].checked = false
                note.blocks[index].collapsed = false
                if type == .callout {
                    note.blocks[index].calloutIcon = "💡"
                }
            }
            if type == .code || type == .math {
                requestFocus(blockID, selection: 0)
            }
            return true
        }

        if plain.hasPrefix("```") && plain.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "```" {
                mutateNote { note in
                    note.blocks[index].type = .code
                    note.blocks[index].text = .empty
                }
                requestFocus(blockID, selection: 0)
                return true
            }
        }

        // The numbered-list pattern can only match when the text starts with a
        // digit or an ASCII letter, so skip the regex scan for other keystrokes.
        if let first = plain.utf16.first,
           (first >= 48 && first <= 57) ||
           (first >= 65 && first <= 90) ||
           (first >= 97 && first <= 122),
           let numbered = Self.numberedPrefixLength(in: plain) {
            let range = NSRange(location: 0, length: numbered)
            let remaining = text.removingUTF16Range(range)
            mutateNote { note in
                note.blocks[index].type = .numberedList
                note.blocks[index].text = remaining
            }
            return true
        }

        return false
    }

    private static let markdownMappings: [(String, BlockType)] = [
        ("###### ", .heading6),
        ("##### ", .heading5),
        ("#### ", .heading4),
        ("### ", .heading3),
        ("## ", .heading2),
        ("# ", .heading1),
        ("``` ", .code),
        ("$$ ", .math),
        ("> ", .toggle),
        ("\" ", .quote),
        ("- ", .bulletedList),
        ("* ", .bulletedList),
        ("+ ", .bulletedList),
        ("[] ", .todo),
        ("[ ] ", .todo)
    ]

    private static let numberedPrefixRegex = try? NSRegularExpression(
        pattern: "^(?:[0-9]+|[a-zA-Z]|[ivxlcdmIVXLCDM]+)\\. "
    )

    private static func numberedPrefixLength(in text: String) -> Int? {
        guard let regex = numberedPrefixRegex,
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else {
            return nil
        }
        return match.range.length
    }

    // MARK: - Slash menu

    var filteredSlashCommands: [SlashCommand] {
        SlashCommand.filtered(by: slashMenu?.query ?? "")
    }

    func updateSlashMenu(blockID: UUID, range: NSRange, query: String) {
        if var state = slashMenu, state.blockID == blockID {
            if state.query != query {
                state.selectedIndex = 0
            }
            state.range = range
            state.query = query
            state.selectedIndex = min(state.selectedIndex, max(filteredSlashCommands.count - 1, 0))
            slashMenu = state
        } else {
            slashMenu = SlashMenuState(blockID: blockID, range: range, query: query, selectedIndex: 0)
        }
    }

    func closeSlashMenu(blockID: UUID? = nil) {
        guard let current = slashMenu else { return }
        if let blockID, current.blockID != blockID { return }
        slashMenu = nil
    }

    func moveSlashSelection(_ delta: Int) {
        guard var state = slashMenu else { return }
        let count = filteredSlashCommands.count
        guard count > 0 else { return }
        state.selectedIndex = (state.selectedIndex + delta + count) % count
        slashMenu = state
    }

    func chooseSelectedSlashCommand() {
        guard let state = slashMenu else { return }
        let commands = filteredSlashCommands
        guard commands.indices.contains(state.selectedIndex) else { return }
        chooseSlashCommand(commands[state.selectedIndex])
    }

    func chooseSlashCommand(_ command: SlashCommand) {
        // The command rewrites the block's text from the model; fold in any
        // debounced keystrokes (e.g. the command's query) first.
        flushPendingEditorText()
        guard let state = slashMenu else { return }
        slashMenu = nil
        applySlashCommand(command, blockID: state.blockID, removing: state.range)
    }

    private func applySlashCommand(_ command: SlashCommand, blockID: UUID, removing range: NSRange) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        let cleanedText = note.blocks[index].text.removingUTF16Range(range)
        let oldBlock = note.blocks[index]

        switch command.kind {
        case .turnInto(let type):
            if type == .divider {
                mutateNote { note in
                    note.blocks[index].type = .divider
                    note.blocks[index].text = .empty
                    note.blocks[index].table = nil
                    note.blocks[index].imageAsset = nil
                    note.blocks[index].imagePath = nil
                    note.blocks[index].checked = false
                    note.blocks[index].collapsed = false
                }
                _ = insertParagraph(after: blockID)
                return
            }

            if type == .table {
                var table = oldBlock.table ?? TableData()
                if let first = table.rows.first, first.allSatisfy({ $0.isEmpty }), !cleanedText.isEmpty {
                    table.rows[0][0] = cleanedText.plainText
                }
                mutateNote { note in
                    note.blocks[index].type = .table
                    note.blocks[index].table = table
                    note.blocks[index].text = .empty
                    note.blocks[index].checked = false
                    note.blocks[index].collapsed = false
                }
                _ = insertParagraph(after: blockID)
                return
            }

            if type == .database {
                mutateNote { note in
                    note.blocks[index].type = .database
                    note.blocks[index].text = .empty
                    note.blocks[index].databasePath = nil
                    note.blocks[index].databaseViewID = nil
                    note.blocks[index].imageAsset = nil
                    note.blocks[index].imagePath = nil
                    note.blocks[index].table = nil
                    note.blocks[index].checked = false
                    note.blocks[index].collapsed = false
                }
                _ = insertParagraph(after: blockID)
                return
            }

            mutateNote { note in
                note.blocks[index].type = type
                note.blocks[index].text = cleanedText
                note.blocks[index].checked = false
                note.blocks[index].collapsed = false
                if type == .callout, note.blocks[index].calloutIcon.isEmpty {
                    note.blocks[index].calloutIcon = "💡"
                }
                if type != .code {
                    note.blocks[index].codeLanguage = ""
                }
                note.blocks[index].imageAsset = nil
                note.blocks[index].imagePath = nil
                note.blocks[index].databasePath = nil
                note.blocks[index].databaseViewID = nil
            }

            if type.isFocusableForNavigation {
                requestFocus(blockID, selection: cleanedText.utf16Count)
            }

        case .pdf:
            let panel = NSOpenPanel()
            panel.title = "Choose a PDF"
            panel.prompt = "Insert"
            panel.allowedContentTypes = [.pdf]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false

            guard panel.runModal() == .OK, let url = panel.url else {
                mutateNote { $0.blocks[index].text = cleanedText }
                return
            }

            guard let projectStore, let currentFileURL else {
                let alert = NSAlert()
                alert.messageText = "Open a project to insert a PDF"
                alert.runModal()
                mutateNote { $0.blocks[index].text = cleanedText }
                return
            }

            do {
                let path = try projectStore.importFile(
                    from: url,
                    forNoteAt: currentFileURL,
                    attachmentFolder: attachmentFolder
                )
                mutateNote { note in
                    note.blocks[index].type = .pdf
                    note.blocks[index].text = .empty
                    note.blocks[index].pdfPath = path
                    note.blocks[index].pdfPage = nil
                    note.blocks[index].imageAsset = nil
                    note.blocks[index].imagePath = nil
                    note.blocks[index].table = nil
                    note.blocks[index].checked = false
                    note.blocks[index].collapsed = false
                }
                refreshProjectFiles()
                _ = insertParagraph(after: blockID)
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could not import PDF"
                alert.informativeText = error.localizedDescription
                alert.runModal()
                mutateNote { $0.blocks[index].text = cleanedText }
            }
            return

        case .duplicate:
            var copy = oldBlock
            copy.id = UUID()
            copy.text = cleanedText
            copy.collapsed = false
            mutateNote { $0.blocks.insert(copy, at: index + 1) }
            if copy.type.isFocusableForNavigation {
                requestFocus(copy.id, selection: copy.text.utf16Count)
            }

        case .delete:
            mutateNote { $0.blocks.remove(at: index) }
            if note.blocks.isEmpty {
                let block = Block()
                mutateNote { $0.blocks = [block] }
                requestFocus(block.id, selection: 0)
            } else if index < note.blocks.count {
                let next = note.blocks[index]
                if next.type.isFocusableForNavigation {
                    requestFocus(next.id, selection: 0)
                }
            } else if let previous = note.blocks.last, previous.type.isFocusableForNavigation {
                requestFocus(previous.id, selection: previous.text.utf16Count)
            }
        }
    }

    // MARK: - Tables and images

    func setTableCell(blockID: UUID, row: Int, column: Int, value: String) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }),
              var table = note.blocks[index].table,
              table.cell(row: row, column: column) != value else {
            return
        }
        table.setCell(row: row, column: column, value: value)
        mutateNote(undoable: false) { $0.blocks[index].table = table }
    }

    func tableCell(blockID: UUID, row: Int, column: Int) -> String {
        guard let block = documentCacheSnapshot.blocksByID[blockID],
              let table = block.table else {
            return ""
        }
        return table.cell(row: row, column: column)
    }

    func addTableRow(_ blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }),
              var table = note.blocks[index].table else { return }
        table.addRow()
        mutateNote { $0.blocks[index].table = table }
    }

    func addTableColumn(_ blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }),
              var table = note.blocks[index].table else { return }
        table.addColumn()
        mutateNote { $0.blocks[index].table = table }
    }

    func removeTableRow(_ blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }),
              var table = note.blocks[index].table else { return }
        table.removeLastRow()
        mutateNote { $0.blocks[index].table = table }
    }

    func removeTableColumn(_ blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }),
              var table = note.blocks[index].table else { return }
        table.removeLastColumn()
        mutateNote { $0.blocks[index].table = table }
    }

    func imageURL(for block: Block) -> URL? {
        if let asset = block.imageAsset {
            return store.imageURL(for: asset)
        }
        guard let path = block.imagePath, let projectStore,
              let resolved = projectStore.resolveImagePath(path, relativeTo: currentFileURL) else {
            return nil
        }
        if FileManager.default.fileExists(atPath: resolved.path) {
            return resolved
        }
        return cachedFileLookup(named: path, using: projectStore) ?? resolved
    }

    func pdfURL(for block: Block) -> URL? {
        guard let path = block.pdfPath, let projectStore,
              let resolved = projectStore.resolveImagePath(path, relativeTo: currentFileURL) else {
            return nil
        }
        if FileManager.default.fileExists(atPath: resolved.path) {
            return resolved
        }
        return cachedFileLookup(named: path, using: projectStore) ?? resolved
    }

    /// `findFile(named:)` enumerates the whole project, so remember its result
    /// for views that resolve the same missing path on every body pass. The
    /// cheap existence check above still runs each time, preserving what the
    /// callers returned before.
    private func cachedFileLookup(named path: String, using projectStore: ProjectStore) -> URL? {
        let key = projectStore.folderURL.standardizedFileURL.path + "\u{0}" + path
        if let cached = imageLookupCache[key] {
            switch cached {
            case .found(let url):
                return url
            case .missing:
                return nil
            }
        }

        let found = projectStore.findFile(named: path)
        if imageLookupCache.count >= Self.imageLookupCacheLimit {
            imageLookupCache.removeAll(keepingCapacity: true)
        }
        if let found {
            imageLookupCache[key] = .found(found)
        } else {
            imageLookupCache[key] = .missing
        }
        return found
    }

    func importDroppedFiles(_ urls: [URL], before targetID: UUID?) {
        let blocks = urls.compactMap { makeDroppedBlock(from: $0) }
        guard !blocks.isEmpty else { return }

        let index: Int
        if let targetID,
           let targetIndex = note.blocks.firstIndex(where: { $0.id == targetID }) {
            index = targetIndex
        } else {
            index = note.blocks.count
        }

        mutateNote { note in
            note.blocks.insert(contentsOf: blocks, at: min(index, note.blocks.count))
        }
        refreshProjectFiles()
    }

    private func makeDroppedBlock(from url: URL) -> Block? {
        let ext = url.pathExtension.lowercased()
        let isPDF = ext == "pdf"
        let isImage = UTType(filenameExtension: ext)?.conforms(to: .image) == true

        guard isPDF || isImage else { return nil }

        guard let currentFileURL, let projectStore else {
            guard isImage,
                  let asset = try? store.importImage(from: url) else {
                return nil
            }
            return Block(type: .image, imageAsset: asset)
        }

        let path: String
        if let relative = projectStore.relativePath(from: currentFileURL, to: url) {
            path = relative
        } else if let imported = try? projectStore.importFile(
            from: url,
            forNoteAt: currentFileURL,
            attachmentFolder: attachmentFolder
        ) {
            path = imported
        } else {
            path = url.path
        }

        if isPDF {
            return Block(type: .pdf, pdfPath: path)
        }
        return Block(type: .image, imagePath: path, usesWikiImageSyntax: true)
    }

    func chooseImage(for blockID: UUID) {
        let panel = NSOpenPanel()
        panel.title = "Choose an image"
        panel.prompt = "Insert"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }

            if let projectStore, let currentFileURL {
                let path = try projectStore.importImage(
                    from: url,
                    forNoteAt: currentFileURL,
                    attachmentFolder: attachmentFolder
                )
                mutateNote { note in
                    note.blocks[index].imagePath = path
                    note.blocks[index].imageAsset = nil
                }
            } else {
                let asset = try store.importImage(from: url)
                mutateNote { note in
                    note.blocks[index].imageAsset = asset
                    note.blocks[index].imagePath = nil
                }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not import image"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    func removeImage(from blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        mutateNote { note in
            note.blocks[index].imageAsset = nil
            note.blocks[index].imagePath = nil
        }
    }

    // MARK: - Databases

    func databaseFolders() -> [String] {
        guard let projectURL else { return [] }
        return DatabaseStore.listFolders(projectRoot: projectURL)
    }

    func setDatabasePath(_ path: String, for blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        mutateNote { note in
            note.blocks[index].databasePath = path
            note.blocks[index].databaseViewID = DatabaseLayout.list.rawValue
        }
    }

    func setDatabaseViewID(_ viewID: String, for blockID: UUID) {
        guard let index = note.blocks.firstIndex(where: { $0.id == blockID }) else { return }
        mutateNote { note in
            note.blocks[index].databaseViewID = viewID
        }
    }

    func openDatabaseRow(_ row: DatabaseRow) {
        let file = projectFiles.first(where: {
            $0.url.standardizedFileURL == row.url.standardizedFileURL
        }) ?? ProjectFile(
            url: row.url,
            relativePath: row.relativePath,
            modifiedAt: row.modifiedAt
        )

        if row.isMarkdown {
            guard currentFileURL?.standardizedFileURL != row.url.standardizedFileURL else {
                return
            }
            pushCurrentFileForBackNavigation()
            openFile(file, skipSave: false)
        } else {
            presentAsset(file)
        }
    }

    @discardableResult
    func createDatabaseRow(
        in folderURL: URL,
        title: String = "Untitled",
        values: [String: String] = [:]
    ) -> URL? {
        do {
            let url = try DatabaseStore.createRow(
                folderURL: folderURL,
                title: title,
                values: values
            )
            refreshProjectFiles()
            let relative = projectURL.map {
                DatabaseStore.relativePath(from: $0, to: url)
            } ?? url.lastPathComponent
            let file = projectFiles.first(where: {
                $0.url.standardizedFileURL == url.standardizedFileURL
            }) ?? ProjectFile(
                url: url,
                relativePath: relative,
                modifiedAt: Date()
            )
            pushCurrentFileForBackNavigation()
            openFile(file, skipSave: false)
            return url
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not create database row"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return nil
        }
    }

    /// Keeps the open editor in sync when a database property is edited for
    /// the note that is currently open. Returns true when the URL matched.
    @discardableResult
    func syncDatabasePropertyValue(_ value: String, propertyID: String, for url: URL) -> Bool {
        guard currentFileURL?.standardizedFileURL == url.standardizedFileURL else {
            return false
        }
        mutateNote(undoable: false) { note in
            let base = note.frontmatter ?? "---\n---\n"
            note.frontmatter = DatabaseStore.updatingFrontmatter(
                base,
                values: [propertyID: value]
            )
        }
        return true
    }

    /// Updates a database property on the note that is currently open. The
    /// value is written to frontmatter and saved with the note.
    func setNoteDatabaseValue(_ value: String, for property: DatabaseProperty) {
        guard !property.type.isComputed else { return }
        mutateNote(undoable: false) { note in
            let base = note.frontmatter ?? "---\n---\n"
            note.frontmatter = DatabaseStore.updatingFrontmatter(
                base,
                values: [property.id: value]
            )
        }
    }

    // MARK: - Projects

    func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open a Folder as a Project"
        panel.prompt = "Open Project"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = projectURL

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(at: url)
    }

    func openProject(at url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            let alert = NSAlert()
            alert.messageText = "Could not open project"
            alert.runModal()
            return
        }

        saveNow()

        let standardized = url.standardizedFileURL
        projectURL = standardized
        projectStore = ProjectStore(folderURL: standardized)
        currentFileURL = nil
        selectedFileID = nil
        focusedBlockID = nil
        clearBlockSelection()
        slashMenu = nil
        dropTarget = nil
        navigationStack.removeAll()
        presentedAsset = nil

        UserDefaults.standard.set(standardized.path, forKey: Self.lastProjectPathKey)
        UserDefaults.standard.removeObject(forKey: Self.lastSelectedPathKey)
        refreshProjectFiles()

        // Opening a folder shows the empty state until the user picks a note.
        currentFileURL = nil
        selectedFileID = nil
        note = Note(title: "Untitled", blocks: [Block()])
        noteDidChange()
        hasUnsavedChanges = false
        saveState = .saved
    }

    func closeProject() {
        flushPendingEditorText()
        saveNow()
        projectURL = nil
        projectStore = nil
        imageLookupCache.removeAll(keepingCapacity: true)
        projectFiles = []
        selectedFileID = nil
        currentFileURL = nil
        UserDefaults.standard.removeObject(forKey: Self.lastProjectPathKey)

        if let loaded = store.load() {
            note = loaded
        } else {
            note = .welcome
            try? store.save(note)
        }
        noteDidChange()

        focusedBlockID = nil

        clearBlockSelection()
        focusRequest = nil
        slashMenu = nil
        dropTarget = nil
        navigationStack.removeAll()
        presentedAsset = nil
        hasUnsavedChanges = false
        saveState = .saved
        if let first = note.blocks.first(where: { $0.type.isFocusableForNavigation }) {
            requestFocus(first.id, selection: 0)
        }
    }

    func refreshProjectFiles() {
        lastProjectFilesRefresh = Date()
        // A refreshed listing can change where a missing file resolves.
        imageLookupCache.removeAll(keepingCapacity: true)

        guard let projectStore else {
            if !projectFiles.isEmpty {
                projectFiles = []
            }
            return
        }

        do {
            let files = try projectStore.listProjectFiles()
            applyProjectFiles(files)
        } catch {
            NSLog("Luminotes: could not list project files: \(error)")
        }
    }

    /// Applies a freshly scanned file list, publishing only when it changed.
    private func applyProjectFiles(_ files: [ProjectFile]) {
        if files != projectFiles {
            projectFiles = files
        }

        if let currentFileURL,
           let match = files.first(where: {
               $0.url.standardizedFileURL == currentFileURL.standardizedFileURL
           }) {
            if selectedFileID != match.id {
                selectedFileID = match.id
            }
        } else if let selectedFileID,
                  !files.contains(where: { $0.id == selectedFileID }) {
            self.selectedFileID = nil
        }
    }

    /// Refreshes the project listing when the app becomes active, at most once
    /// every couple of seconds, and off the main thread to keep activation
    /// responsive on large folders.
    private func refreshProjectFilesAfterActivation() {
        let now = Date()
        if let lastProjectFilesRefresh,
           now.timeIntervalSince(lastProjectFilesRefresh) < 2 {
            return
        }
        lastProjectFilesRefresh = now

        guard let projectStore else {
            if !projectFiles.isEmpty {
                projectFiles = []
            }
            return
        }

        let folderURL = projectStore.folderURL
        Task.detached(priority: .utility) { [weak self] in
            do {
                let files = try projectStore.listProjectFiles()
                await self?.applyProjectFiles(files, for: folderURL)
            } catch {
                NSLog("Luminotes: could not list project files: \(error)")
            }
        }
    }

    /// Applies a background scan only if it still belongs to the open project.
    private func applyProjectFiles(_ files: [ProjectFile], for folderURL: URL) {
        guard projectURL?.standardizedFileURL == folderURL.standardizedFileURL else {
            return
        }
        imageLookupCache.removeAll(keepingCapacity: true)
        applyProjectFiles(files)
    }

    func openFile(_ file: ProjectFile) {
        guard file.isMarkdown else {
            presentAsset(file)
            return
        }
        navigationStack.removeAll()
        openFile(file, skipSave: false)
    }

    func presentAsset(_ file: ProjectFile) {
        guard file.isAsset else { return }
        presentedAsset = file
    }

    func goBack() {
        guard let previous = navigationStack.popLast() else { return }
        openFile(previous, skipSave: false)
    }

    private func pushCurrentFileForBackNavigation() {
        guard let currentFileURL, let projectURL else { return }
        if navigationStack.last?.url.standardizedFileURL == currentFileURL.standardizedFileURL {
            return
        }
        let relative = DatabaseStore.relativePath(from: projectURL, to: currentFileURL)
        let file = projectFiles.first(where: {
            $0.url.standardizedFileURL == currentFileURL.standardizedFileURL
        }) ?? ProjectFile(
            url: currentFileURL,
            relativePath: relative,
            modifiedAt: Date()
        )
        navigationStack.append(file)
    }

    private func openFile(_ file: ProjectFile, skipSave: Bool) {
        // Never replace a note while a keystroke is still only in the text
        // view. This also covers the skipSave callers.
        flushPendingEditorText()
        let urlBeforeSave = currentFileURL
        if !skipSave {
            saveNow()
        }

        // Clicking the note that is already open should not reload it from
        // disk: the just-committed save may still be writing in the background.
        if let urlBeforeSave,
           urlBeforeSave.standardizedFileURL == file.url.standardizedFileURL {
            return
        }

        guard let projectStore else { return }

        let previousURL = currentFileURL
        let targetURL: URL
        if let previousURL,
           previousURL.standardizedFileURL == file.url.standardizedFileURL,
           FileManager.default.fileExists(atPath: previousURL.path) {
            targetURL = previousURL
        } else {
            targetURL = file.url
        }

        do {
            let markdown = try projectStore.readMarkdown(at: targetURL)
            let document = MarkdownParser.parse(markdown)
            let title = targetURL.deletingPathExtension().lastPathComponent

            note = Note(
                title: title,
                blocks: document.blocks,
                frontmatter: document.frontmatter
            )
            noteDidChange()
            currentFileURL = targetURL
            refreshProjectFiles()
            selectedFileID = projectFiles.first(where: {
                $0.url.standardizedFileURL == targetURL.standardizedFileURL
            })?.id ?? file.relativePath

            focusedBlockID = nil

            clearBlockSelection()
            lastFocusedBlockID = nil
            slashMenu = nil
            focusRequest = nil
            dropTarget = nil
            hasUnsavedChanges = false
            saveState = .saved
            UserDefaults.standard.set(selectedFileID, forKey: Self.lastSelectedPathKey)

            if let first = note.blocks.first(where: { $0.type.isFocusableForNavigation }) {
                requestFocus(first.id, selection: 0)
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not open Markdown file"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    func createProjectNote() {
        guard let projectStore else {
            newScratchNote()
            return
        }

        saveNow()

        do {
            let file = try projectStore.createNote()
            refreshProjectFiles()
            openFile(file, skipSave: true)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not create note"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    func openLink(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(url)
            return true
        }

        guard url.scheme?.lowercased() == "luminotes",
              url.host == "open",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = components.queryItems?
                .first(where: { $0.name == "target" })?.value?
                .removingPercentEncoding,
              !target.isEmpty else {
            return false
        }

        let normalized = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetStem = (normalized as NSString).deletingPathExtension

        if let file = projectFiles.first(where: { file in
            file.displayName.localizedCaseInsensitiveCompare(normalized) == .orderedSame ||
                file.displayName.localizedCaseInsensitiveCompare(targetStem) == .orderedSame ||
                file.relativePath.localizedCaseInsensitiveCompare(normalized) == .orderedSame ||
                file.url.lastPathComponent.localizedCaseInsensitiveCompare(normalized) == .orderedSame
        }) {
            openFile(file)
            return true
        }

        guard let projectStore else { return false }
        if let fileURL = projectStore.findFile(named: normalized) {
            let ext = fileURL.pathExtension.lowercased()
            if ext == "md" || ext == "markdown" {
                let base = projectURL?.standardizedFileURL.path ?? ""
                let path = fileURL.standardizedFileURL.path
                let relative = path.hasPrefix(base + "/")
                    ? String(path.dropFirst(base.count + 1))
                    : fileURL.lastPathComponent
                openFile(
                    ProjectFile(
                        url: fileURL.standardizedFileURL,
                        relativePath: relative,
                        modifiedAt: Date()
                    )
                )
            } else {
                NSWorkspace.shared.open(fileURL)
            }
            return true
        }

        return false
    }

    func revealCurrentFileInFinder() {
        guard let currentFileURL else {
            revealProjectInFinder()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([currentFileURL])
    }

    func revealProjectInFinder() {
        if let projectURL {
            NSWorkspace.shared.open(projectURL)
        }
    }

    private func restoreLastProject() {
        flushPendingEditorText()
        guard let path = UserDefaults.standard.string(forKey: Self.lastProjectPathKey) else { return }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            UserDefaults.standard.removeObject(forKey: Self.lastProjectPathKey)
            return
        }

        projectURL = url
        projectStore = ProjectStore(folderURL: url)
        refreshProjectFiles()
        navigationStack.removeAll()

        // Restore the note the user last had open, but never pick one for them.
        guard let preferred = UserDefaults.standard.string(forKey: Self.lastSelectedPathKey),
              let file = projectFiles.first(where: {
                  $0.isMarkdown && $0.relativePath == preferred
              }) else {
            currentFileURL = nil
            selectedFileID = nil
            note = Note(title: "Untitled", blocks: [Block()])
            noteDidChange()
            hasUnsavedChanges = false
            saveState = .saved
            return
        }
        openFile(file, skipSave: true)
    }

    // MARK: - Note actions

    func newNote() {
        if isProjectOpen {
            createProjectNote()
        } else {
            newScratchNote()
        }
    }

    private func newScratchNote() {
        flushPendingEditorText()
        saveNow()
        let fresh = Note(title: "Untitled", blocks: [Block()])
        note = fresh
        noteDidChange()
        lastFocusedBlockID = fresh.blocks.first?.id
        focusedBlockID = nil
        clearBlockSelection()
        slashMenu = nil
        hasUnsavedChanges = true
        scheduleSave()
        if let first = fresh.blocks.first {
            requestFocus(first.id, selection: 0)
        }
    }

    func exportMarkdown() {
        flushPendingEditorText()
        let panel = NSSavePanel()
        let safeTitle = note.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = (safeTitle.isEmpty ? "Untitled" : safeTitle) + ".md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let markdown = MarkdownCodec.export(note)
            try markdown.write(to: url, atomically: true, encoding: .utf8)

            let exportDirectory = url.deletingLastPathComponent()
            let imageAssets = note.blocks.compactMap(\.imageAsset)
            if !imageAssets.isEmpty {
                let assetsDirectory = exportDirectory.appendingPathComponent("Assets", isDirectory: true)
                try FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
                for asset in imageAssets {
                    let source = store.imageURL(for: asset)
                    let destination = assetsDirectory.appendingPathComponent(asset)
                    if FileManager.default.fileExists(atPath: source.path),
                       !FileManager.default.fileExists(atPath: destination.path) {
                        try FileManager.default.copyItem(at: source, to: destination)
                    }
                }
            }

            if let projectStore {
                for path in note.blocks.compactMap(\.imagePath) {
                    guard !path.hasPrefix("/"),
                          !path.contains("://"),
                          let source = projectStore.resolveImagePath(path, relativeTo: currentFileURL) else {
                        continue
                    }
                    let destination = exportDirectory.appendingPathComponent(path)
                    guard FileManager.default.fileExists(atPath: source.path),
                          !FileManager.default.fileExists(atPath: destination.path) else {
                        continue
                    }
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try FileManager.default.copyItem(at: source, to: destination)
                }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not export Markdown"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
