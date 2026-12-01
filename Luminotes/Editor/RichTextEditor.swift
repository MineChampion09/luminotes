import AppKit
import SwiftUI

/// A single block's text editor. It wraps a TextKit view so Luminotes can
/// provide live inline styles, precise caret control, and keyboard navigation
/// between blocks while keeping SwiftUI's declarative layout.
struct RichTextEditor: NSViewRepresentable {
    let viewModel: EditorViewModel
    let block: Block
    let placeholder: String
    let minHeight: CGFloat
    let focusRequest: FocusRequest?
    @AppStorage("Luminotes.justifyText") private var justifyText = true
    @AppStorage(BlockTypography.bodyFontSizeKey) private var bodyFontSize = 16.0
    @AppStorage(BlockTypography.lineSpacingKey) private var lineSpacing = 4.0
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel, blockID: block.id)
    }

    func makeNSView(context: Context) -> BlockTextContainerView {
        let textView = BlockTextView()
        let container = BlockTextContainerView(textView: textView)
        container.blockID = block.id
        container.minimumHeight = minHeight

        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = []
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.usesFindBar = true
        textView.insertionPointColor = .controlAccentColor
        // Markdown editing does not benefit from these and they add per-keystroke
        // work (especially spell checking and text completion).
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false

        textView.delegate = context.coordinator
        textView.onKeyDown = { [weak coordinator = context.coordinator] event in
            coordinator?.handleKey(event) ?? false
        }
        textView.onMathAttachmentClick = { [weak coordinator = context.coordinator] index, latex in
            coordinator?.presentInlineMathEditor(at: index, latex: latex) ?? false
        }
        textView.onLinkClick = { [weak viewModel] url in
            viewModel?.openLink(url) ?? false
        }

        context.coordinator.attach(textView: textView, container: container)
        context.coordinator.update(block: block, placeholder: placeholder, minHeight: minHeight, force: true, justified: justifyText, fontSize: bodyFontSize, lineSpacing: lineSpacing, colorScheme: colorScheme, focusRequest: focusRequest)
        return container
    }

    func updateNSView(_ container: BlockTextContainerView, context: Context) {
        container.blockID = block.id
        context.coordinator.update(block: block, placeholder: placeholder, minHeight: minHeight, force: false, justified: justifyText, fontSize: bodyFontSize, lineSpacing: lineSpacing, colorScheme: colorScheme, focusRequest: focusRequest)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BlockTextContainerView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let height = nsView.requiredHeight(for: width)
        return CGSize(width: width, height: height)
    }

    static func dismantleNSView(_ nsView: BlockTextContainerView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private let viewModel: EditorViewModel
        private var blockID: UUID
        private weak var textView: BlockTextView?
        private weak var container: BlockTextContainerView?

        private var lastPublished: RichText?
        private var lastType: BlockType?
        private var lastPlaceholder: String?
        private var lastMinHeight: CGFloat = 0
        private var lastBaseFont: NSFont?
        private var lastJustified = false
        private var lastFontSize: Double = 0
        private var lastLineSpacing: Double = 0
        private var lastColorScheme: ColorScheme?
        private var isProgrammaticUpdate = false
        private var handledFocusToken: UUID?
        private var suppressedSlashLocation: Int?
        private var inlineMathPopover: NSPopover?

        /// Text typed since the last model publication. The text view is the
        /// source of truth while typing; publishing is debounced so SwiftUI,
        /// autosave, and the document cache don't wake up on every keystroke.
        private var pendingText: RichText?
        private var pendingBlockID: UUID?
        private var pendingTask: Task<Void, Never>?
        private var isFlusherInstalled = false
        private let flusherToken = UUID()

        private static let pendingFlushDelay: UInt64 = 120_000_000
        private static let markdownClosers: Set<unichar> = [42, 95, 126, 96, 41] // * _ ~ ` )

        init(viewModel: EditorViewModel, blockID: UUID) {
            self.viewModel = viewModel
            self.blockID = blockID
        }

        isolated deinit {
            pendingTask?.cancel()
        }

        func attach(textView: BlockTextView, container: BlockTextContainerView) {
            self.textView = textView
            self.container = container
        }

        func update(
            block: Block,
            placeholder: String,
            minHeight: CGFloat,
            force: Bool,
            justified: Bool,
            fontSize: Double,
            lineSpacing: Double,
            colorScheme: ColorScheme,
            focusRequest: FocusRequest?
        ) {
            if block.id != blockID {
                // A queued keystroke belongs to the block that was being
                // edited. Publish it before this coordinator represents a
                // different block, and force the text view to adopt the new
                // block's text even when both blocks happen to look alike.
                flushPendingText()
                blockID = block.id
                lastPublished = nil
            }

            guard let textView, let container else { return }
            if abs(container.minimumHeight - minHeight) > 0.5 {
                container.minimumHeight = minHeight
            }

            let baseFont = BlockTypography.font(
                for: block.type,
                bodyFontSize: CGFloat(fontSize)
            )
            let textColor = BlockTypography.color(for: block.type)
            let paragraphStyle = BlockTypography.paragraphStyle(
                for: block.type,
                justified: justified,
                lineSpacing: CGFloat(lineSpacing)
            )
            let fontChanged = lastBaseFont != baseFont

            let needsTextUpdate = force ||
                lastPublished != block.text ||
                lastType != block.type ||
                lastPlaceholder != placeholder ||
                abs(lastMinHeight - minHeight) > 0.5 ||
                lastJustified != justified ||
                lastFontSize != fontSize ||
                lastLineSpacing != lineSpacing ||
                lastColorScheme != colorScheme

            // While typing is debounced the text view is deliberately ahead of
            // the model. Applying the model's older text here would overwrite
            // what the user just typed, so leave the text view alone until the
            // pending text has been published. Focus requests below still run.
            let textViewIsAheadOfModel = pendingText != nil && !force

            if needsTextUpdate && !textViewIsAheadOfModel {
                let previousSelection = textView.selectedRange()
                let wasFirstResponder = textView.window?.firstResponder === textView

                textView.placeholder = placeholder
                textView.baseFont = baseFont
                textView.textContainerInset = NSSize(width: 0, height: block.type == .code ? 8 : 2)

                isProgrammaticUpdate = true
                let attributed = BlockAttributedStringCache.shared.attributedString(
                    for: block.text,
                    type: block.type,
                    baseFont: baseFont,
                    color: textColor,
                    paragraphStyle: paragraphStyle,
                    fontSize: fontSize,
                    lineSpacing: lineSpacing,
                    justified: justified,
                    colorSchemeIsDark: colorScheme == .dark
                )
                textView.textStorage?.setAttributedString(attributed)

                let length = textView.string.utf16.count
                let location = min(previousSelection.location, length)
                textView.setSelectedRange(NSRange(location: location, length: 0))
                textView.typingAttributes = defaultTypingAttributes(
                    font: baseFont,
                    color: textColor,
                    paragraphStyle: paragraphStyle
                )
                isProgrammaticUpdate = false

                lastPublished = block.text
                lastType = block.type
                lastPlaceholder = placeholder
                lastMinHeight = minHeight
                lastBaseFont = baseFont
                lastJustified = justified
                lastFontSize = fontSize
                lastLineSpacing = lineSpacing
                lastColorScheme = colorScheme

                // Mirror the layout inputs only after the text has actually
                // been applied, so a cache key can never describe content the
                // text view does not contain.
                container.blockType = block.type
                container.blockIndent = block.indent
                container.bodyFontSize = fontSize
                container.lineSpacing = lineSpacing
                container.justified = justified
                container.colorSchemeIsDark = colorScheme == .dark

                if wasFirstResponder {
                    textView.setSelectedRange(NSRange(location: location, length: 0))
                }

                container.invalidateIntrinsicContentSize()
                textView.needsDisplay = true
            } else if fontChanged {
                textView.baseFont = baseFont
                textView.typingAttributes = defaultTypingAttributes(
                    font: baseFont,
                    color: textColor,
                    paragraphStyle: paragraphStyle
                )
                lastBaseFont = baseFont
                textView.needsDisplay = true
                container.invalidateIntrinsicContentSize()
            }

            if let request = focusRequest,
               request.blockID == blockID,
               request.token != handledFocusToken {
                handledFocusToken = request.token
                DispatchQueue.main.async { [weak self, weak textView] in
                    guard let self, let textView, let window = textView.window else { return }
                    window.makeFirstResponder(textView)
                    let length = textView.string.utf16.count
                    let location = min(max(request.selection ?? length, 0), length)
                    textView.setSelectedRange(NSRange(location: location, length: 0))
                    textView.scrollRangeToVisible(NSRange(location: location, length: 0))
                    self.viewModel.consumeFocusRequest(request.token)
                    self.container?.invalidateIntrinsicContentSize()
                }
            }
        }

        /// Applies a model change directly to the live text view. This keeps
        /// fast typing deterministic when a Markdown shortcut changes a block's
        /// type in the middle of a keystroke.
        private func applyModelBlock(_ block: Block, selection: Int) {
            guard let textView, let container else { return }
            cancelPendingText()

            let baseFont = BlockTypography.font(for: block.type)
            let textColor = BlockTypography.color(for: block.type)
            let paragraphStyle = BlockTypography.paragraphStyle(
                for: block.type,
                justified: lastJustified
            )

            isProgrammaticUpdate = true
            textView.textStorage?.setAttributedString(
                BlockAttributedStringCache.shared.attributedString(
                    for: block.text,
                    type: block.type,
                    baseFont: baseFont,
                    color: textColor,
                    paragraphStyle: paragraphStyle,
                    fontSize: Double(BlockTypography.storedBodyFontSize),
                    lineSpacing: Double(BlockTypography.storedLineSpacing),
                    justified: lastJustified,
                    colorSchemeIsDark: (lastColorScheme ?? .light) == .dark
                )
            )
            let length = textView.string.utf16.count
            textView.setSelectedRange(NSRange(location: min(max(selection, 0), length), length: 0))
            textView.typingAttributes = defaultTypingAttributes(
                font: baseFont,
                color: textColor,
                paragraphStyle: paragraphStyle
            )
            textView.placeholder = block.placeholder
            textView.baseFont = baseFont
            textView.textContainerInset = NSSize(width: 0, height: block.type == .code ? 8 : 2)
            isProgrammaticUpdate = false

            lastPublished = block.text
            lastType = block.type
            lastPlaceholder = block.placeholder
            lastBaseFont = baseFont
            textView.needsDisplay = true

            container.blockType = block.type
            container.blockIndent = block.indent
            container.bodyFontSize = Double(BlockTypography.storedBodyFontSize)
            container.lineSpacing = Double(BlockTypography.storedLineSpacing)
            container.justified = lastJustified
            if let lastColorScheme {
                container.colorSchemeIsDark = lastColorScheme == .dark
            }
            container.invalidateIntrinsicContentSize()
        }

        private func defaultTypingAttributes(
            font: NSFont,
            color: NSColor,
            paragraphStyle: NSParagraphStyle
        ) -> [NSAttributedString.Key: Any] {
            [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle
            ]
        }

        // MARK: - Pending publication

        private func installPendingTextFlusher() {
            guard !isFlusherInstalled else { return }
            isFlusherInstalled = true
            viewModel.installPendingTextFlush(token: flusherToken) { [weak self] in
                self?.flushPendingText()
            }
        }

        /// Publishes the most recent keystroke immediately. The pending value is
        /// cleared before `updateText` runs, so the `scheduleSave` call it
        /// triggers cannot recurse back into another flush.
        private func flushPendingText() {
            guard let text = pendingText, let blockID = pendingBlockID else { return }
            pendingText = nil
            pendingBlockID = nil
            pendingTask?.cancel()
            pendingTask = nil
            viewModel.updateText(blockID, text: text)
        }

        /// Drops queued text because a path already published a newer value
        /// straight from the text view (Markdown shortcut, style toggle, math).
        private func cancelPendingText() {
            pendingText = nil
            pendingBlockID = nil
            pendingTask?.cancel()
            pendingTask = nil
        }

        private func enqueueTextPublication(_ text: RichText) {
            pendingText = text
            pendingBlockID = blockID
            pendingTask?.cancel()
            let delay = Self.pendingFlushDelay
            pendingTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                self?.flushPendingText()
            }
        }

        func tearDown() {
            flushPendingText()
            cancelPendingText()
            isFlusherInstalled = false
            viewModel.clearPendingTextFlush(token: flusherToken)
            textView?.delegate = nil
        }

        /// Repaints the caret's line (plus one line above and below). The text
        /// view already invalidates the glyphs it edited; this only adds the
        /// surrounding line fragments the caret can move into. Empty text or a
        /// height change needs the visible area so the placeholder and reflowed
        /// lines are drawn or erased.
        private func invalidateEditedRegion(fullRepaint: Bool) {
            guard let textView else { return }
            if fullRepaint {
                let visible = textView.visibleRect
                textView.setNeedsDisplay(visible.isEmpty ? textView.bounds : visible)
                return
            }
            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else {
                textView.setNeedsDisplay(textView.visibleRect)
                return
            }

            let nsText = textView.string as NSString
            let length = nsText.length
            let caret = min(textView.selectedRange().location, length)
            let lineRange = nsText.lineRange(for: NSRange(location: caret, length: 0))
            var start = lineRange.location
            var end = lineRange.location + lineRange.length
            if start > 0 {
                start = nsText.lineRange(for: NSRange(location: start - 1, length: 0)).location
            }
            if end < length {
                let nextLine = nsText.lineRange(for: NSRange(location: end, length: 0))
                end = nextLine.location + nextLine.length
            }

            let characterRange = NSRange(location: start, length: max(end - start, 1))
            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: characterRange,
                actualCharacterRange: nil
            )
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textView.textContainerInset.width
            rect.origin.y += textView.textContainerInset.height
            textView.setNeedsDisplay(rect.insetBy(dx: -2, dy: -2))
        }

        // MARK: - NSTextViewDelegate

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate,
                  let textView,
                  let storage = textView.textStorage,
                  !textView.hasMarkedText() else {
                return
            }

            installPendingTextFlusher()

            if lastType != .code && lastType != .math {
                // Only run the inline-format regexes when the user just typed a
                // closing delimiter. Running all of them on every keystroke is
                // what made ordinary typing expensive.
                let cursor = textView.selectedRange().location
                let nsString = storage.string as NSString
                let lastCode: unichar = (cursor > 0 && cursor <= nsString.length)
                    ? nsString.character(at: cursor - 1)
                    : 0
                if Self.markdownClosers.contains(lastCode) {
                    autoformatInlineMarkdown(in: textView, storage: storage)
                }
                if lastCode == 36 { // $
                    autoformatInlineMath(in: textView, storage: storage)
                }
            }

            // Read the text storage directly. `attributedString()` would make a
            // full copy of the block before enumerating its attributes.
            let text = RichText(attributed: storage)
            let wasEmpty = lastPublished?.isEmpty ?? true
            if viewModel.handleMarkdownShortcut(blockID, text: text) {
                cancelPendingText()
                if let updated = viewModel.note.blocks.first(where: { $0.id == blockID }) {
                    applyModelBlock(updated, selection: 0)
                } else {
                    lastPublished = nil
                }
                container?.invalidateIntrinsicContentSizeIfHeightChanged()
                updateSlashContext()
                return
            }

            lastPublished = text
            enqueueTextPublication(text)
            updateSlashContext()
            let heightChanged =
                container?.invalidateIntrinsicContentSizeIfHeightChanged() ?? false
            invalidateEditedRegion(
                fullRepaint: wasEmpty || text.isEmpty || heightChanged
            )
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isProgrammaticUpdate else { return }
            updateSlashContext()
        }

        func textDidBeginEditing(_ notification: Notification) {
            suppressedSlashLocation = nil
            installPendingTextFlusher()
            // Pending text cannot survive a focus change anyway; fold it in
            // before adopting the new state.
            flushPendingText()
            textView?.needsDisplay = true
            viewModel.focusChanged(to: blockID)
            updateSlashContext()
        }

        func textDidEndEditing(_ notification: Notification) {
            flushPendingText()
            isFlusherInstalled = false
            viewModel.clearPendingTextFlush(token: flusherToken)
            textView?.needsDisplay = true
            if viewModel.focusedBlockID == blockID {
                viewModel.focusChanged(to: nil)
            }
        }

        // MARK: - Inline math editing

        func presentInlineMathEditor(at index: Int, latex: String) -> Bool {
            guard let textView,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer,
                  index < (textView.textStorage?.length ?? 0) else {
                return false
            }

            inlineMathPopover?.performClose(nil)

            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true

            let editor = InlineMathEditorView(
                initialLatex: latex,
                onSave: { [weak self] newLatex in
                    self?.replaceInlineMath(at: index, latex: newLatex)
                    popover.performClose(nil)
                },
                onChange: { [weak self] newLatex in
                    guard !newLatex.isEmpty else { return }
                    self?.replaceInlineMath(at: index, latex: newLatex, refocus: false)
                },
                onCancel: { [weak self] in
                    self?.replaceInlineMath(at: index, latex: latex)
                    popover.performClose(nil)
                }
            )

            let hosting = NSHostingController(rootView: editor)
            popover.contentViewController = hosting
            popover.contentSize = NSSize(width: 368, height: 150)

            let glyphRange = layoutManager.glyphRange(
                forCharacterRange: NSRange(location: index, length: 1),
                actualCharacterRange: nil
            )
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textView.textContainerInset.width
            rect.origin.y += textView.textContainerInset.height
            inlineMathPopover = popover
            popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
            return true
        }

        private func inlineMathNearCaret() -> (index: Int, latex: String)? {
            guard let textView, let storage = textView.textStorage else { return nil }
            let selection = textView.selectedRange()
            let candidates = [selection.location - 1, selection.location]
            for index in candidates where index >= 0 && index < storage.length {
                if let latex = storage.attribute(.luminotesMath, at: index, effectiveRange: nil) as? String {
                    return (index, latex)
                }
            }
            return nil
        }

        private func replaceInlineMath(at index: Int, latex: String, refocus: Bool = true) {
            guard let textView, let storage = textView.textStorage else { return }
            let length = storage.length
            guard index < length,
                  storage.attribute(.luminotesMath, at: index, effectiveRange: nil) != nil else {
                return
            }

            let type = lastType ?? .paragraph
            let baseFont = BlockTypography.font(for: type)
            let color = BlockTypography.color(for: type)
            let paragraphStyle = BlockTypography.paragraphStyle(for: type, justified: lastJustified)

            isProgrammaticUpdate = true
            if latex.isEmpty {
                storage.replaceCharacters(in: NSRange(location: index, length: 1), with: "")
                textView.setSelectedRange(NSRange(location: min(index, storage.length), length: 0))
            } else {
                let replacement = RichText(runs: [RichText.Run(text: "", math: latex)]).attributedString(
                    baseFont: baseFont,
                    color: color,
                    paragraphStyle: paragraphStyle,
                    allowsInlineStyles: true
                )
                storage.replaceCharacters(in: NSRange(location: index, length: 1), with: replacement)
                textView.setSelectedRange(
                    NSRange(location: min(index + replacement.length, storage.length), length: 0)
                )
            }
            isProgrammaticUpdate = false

            textView.typingAttributes = defaultTypingAttributes(
                font: baseFont,
                color: color,
                paragraphStyle: paragraphStyle
            )
            publishCurrentText()
            if refocus {
                textView.window?.makeFirstResponder(textView)
            }
            container?.invalidateIntrinsicContentSize()
        }

        // MARK: - Keyboard

        func handleKey(_ event: NSEvent) -> Bool {
            guard let textView else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            if viewModel.slashMenu?.blockID == blockID {
                switch event.keyCode {
                case 126: // up
                    viewModel.moveSlashSelection(-1)
                    return true
                case 125: // down
                    viewModel.moveSlashSelection(1)
                    return true
                case 36: // return
                    // The command handler reads the block's text from the
                    // model, so fold any debounced keystrokes in first.
                    flushPendingText()
                    viewModel.chooseSelectedSlashCommand()
                    return true
                case 53: // escape
                    suppressedSlashLocation = currentSlashContext()?.range.location
                    viewModel.closeSlashMenu(blockID: blockID)
                    return true
                default:
                    break
                }
            }

            if flags.contains(.command) {
                if flags.contains(.shift), event.keyCode == 126 {
                    viewModel.moveBlockBy(blockID, offset: -1)
                    return true
                }
                if flags.contains(.shift), event.keyCode == 125 {
                    viewModel.moveBlockBy(blockID, offset: 1)
                    return true
                }
                if event.keyCode == 36 {
                    _ = viewModel.insertParagraph(after: blockID)
                    return true
                }

                let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if flags.contains(.shift), key == "m",
                   let math = inlineMathNearCaret() {
                    _ = presentInlineMathEditor(at: math.index, latex: math.latex)
                    return true
                }
                switch key {
                case "n":
                    viewModel.newNote()
                    return true
                case "r" where flags.contains(.shift):
                    flushPendingText()
                    viewModel.focusTitle()
                    return true
                case "b" where !flags.contains(.shift):
                    toggleTrait(.bold)
                    return true
                case "i" where !flags.contains(.shift):
                    toggleTrait(.italic)
                    return true
                case "u" where !flags.contains(.shift):
                    toggleTrait(.underline)
                    return true
                case "e" where flags.contains(.option):
                    viewModel.exportMarkdown()
                    return true
                case "e" where !flags.contains(.shift):
                    toggleTrait(.code)
                    return true
                case "x" where flags.contains(.shift):
                    toggleTrait(.strikethrough)
                    return true
                default:
                    break
                }
            }

            switch event.keyCode {
            case 36: // return
                if flags.contains(.shift) || lastType == .code || lastType == .math {
                    textView.insertText("\n", replacementRange: textView.selectedRange())
                } else {
                    splitBlockAtCaret()
                }
                return true

            case 48: // tab
                if lastType == .code || lastType == .math {
                    textView.insertText("    ", replacementRange: textView.selectedRange())
                } else {
                    viewModel.indentBlock(blockID, delta: flags.contains(.shift) ? -1 : 1)
                }
                return true

            case 51: // delete
                if textView.selectedRange().length == 0, textView.selectedRange().location == 0 {
                    viewModel.handleBackspaceAtStart(blockID)
                    return true
                }
                return false

            case 126: // up
                if textView.selectedRange().length == 0, textView.selectedRange().location == 0 {
                    viewModel.focusPrevious(from: blockID)
                    return true
                }
                return false

            case 125: // down
                if textView.selectedRange().length == 0,
                   textView.selectedRange().location == textView.string.utf16.count {
                    viewModel.focusNext(from: blockID)
                    return true
                }
                return false

            case 123: // left
                if textView.selectedRange().length == 0, textView.selectedRange().location == 0 {
                    viewModel.focusPrevious(from: blockID)
                    return true
                }
                return false

            case 124: // right
                if textView.selectedRange().length == 0,
                   textView.selectedRange().location == textView.string.utf16.count {
                    viewModel.focusNext(from: blockID)
                    return true
                }
                return false

            default:
                return false
            }
        }

        private func splitBlockAtCaret() {
            guard let textView else { return }
            let selection = textView.selectedRange()
            let attributed = textView.textStorage ?? textView.attributedString()
            let leftRange = NSRange(location: 0, length: selection.location)
            let rightLocation = min(selection.location + selection.length, attributed.length)
            let rightRange = NSRange(location: rightLocation, length: attributed.length - rightLocation)

            let before = RichText(attributed: attributed.attributedSubstring(from: leftRange))
            let after = RichText(attributed: attributed.attributedSubstring(from: rightRange))
            viewModel.handleEnter(blockID, before: before, after: after)
        }

        // MARK: - Inline styles

        private enum InlineTrait {
            case bold
            case italic
            case underline
            case strikethrough
            case code

            var attributeKey: NSAttributedString.Key {
                switch self {
                case .bold: return .luminotesBold
                case .italic: return .luminotesItalic
                case .underline: return .luminotesUnderline
                case .strikethrough: return .luminotesStrikethrough
                case .code: return .luminotesCode
                }
            }
        }

        private func toggleTrait(_ trait: InlineTrait) {
            guard let textView else { return }
            let selection = textView.selectedRange()

            if selection.length == 0 {
                var attributes = textView.typingAttributes
                let isOn = attributes[trait.attributeKey] as? Bool ?? false
                attributes[trait.attributeKey] = isOn ? nil : true
                attributes[.font] = font(for: attributes)
                textView.typingAttributes = attributes
                return
            }

            let isOn = textView.textStorage?.attribute(
                trait.attributeKey,
                at: selection.location,
                effectiveRange: nil
            ) as? Bool ?? false

            applyTrait(trait, add: !isOn, range: selection)
            publishCurrentText()
        }

        private func applyTrait(_ trait: InlineTrait, add: Bool, range: NSRange) {
            guard let textView, let storage = textView.textStorage else { return }
            let safe = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            guard safe.length > 0 else { return }

            storage.beginEditing()
            storage.enumerateAttributes(in: safe, options: []) { attributes, subrange, _ in
                var updated = attributes
                updated[trait.attributeKey] = add ? true : nil

                switch trait {
                case .underline:
                    updated[.underlineStyle] = add ? NSUnderlineStyle.single.rawValue : nil
                case .strikethrough:
                    updated[.strikethroughStyle] = add ? NSUnderlineStyle.single.rawValue : nil
                case .code:
                    updated[.backgroundColor] = add ? NSColor.luminotesInlineCodeBackground : nil
                default:
                    break
                }

                updated[.font] = font(for: updated)
                storage.setAttributes(updated, range: subrange)
            }
            storage.endEditing()
        }

        private func font(for attributes: [NSAttributedString.Key: Any]) -> NSFont {
            let base = lastBaseFont ?? .systemFont(ofSize: 16)
            let bold = attributes[.luminotesBold] as? Bool ?? false
            let italic = attributes[.luminotesItalic] as? Bool ?? false
            let code = attributes[.luminotesCode] as? Bool ?? false

            if code {
                return .monospacedSystemFont(
                    ofSize: max(base.pointSize - 1, 11),
                    weight: bold ? .semibold : .regular
                )
            }

            var traits: NSFontDescriptor.SymbolicTraits = []
            if bold { traits.insert(.bold) }
            if italic { traits.insert(.italic) }
            guard !traits.isEmpty else { return base }
            let descriptor = base.fontDescriptor.withSymbolicTraits(traits)
            return NSFont(descriptor: descriptor, size: base.pointSize) ?? base
        }

        private func publishCurrentText() {
            guard let textView else { return }
            cancelPendingText()
            let text = RichText(attributed: textView.textStorage ?? textView.attributedString())
            lastPublished = text
            viewModel.updateText(blockID, text: text)
            container?.invalidateIntrinsicContentSize()
            textView.needsDisplay = true
        }

        // MARK: - Markdown autoformatting

        private struct InlinePattern {
            let regex: NSRegularExpression
            let trait: InlineTrait?
            let isLink: Bool

            init(pattern: String, trait: InlineTrait? = nil, isLink: Bool = false) {
                regex = try! NSRegularExpression(pattern: pattern)
                self.trait = trait
                self.isLink = isLink
            }
        }

        /// Compiled once instead of on every keystroke that closes a delimiter.
        private static let inlinePatterns: [InlinePattern] = [
            InlinePattern(pattern: "\\[([^\\]\\n]+?)\\]\\(([^)\\s]+)\\)", isLink: true),
            InlinePattern(pattern: "\\*\\*(?=\\S)([^*\\n]+?)(?<=\\S)\\*\\*", trait: .bold),
            InlinePattern(pattern: "~~(?=\\S)([^~\\n]+?)(?<=\\S)~~", trait: .strikethrough),
            InlinePattern(pattern: "`(?=\\S)([^`\\n]+?)(?<=\\S)`", trait: .code),
            InlinePattern(pattern: "(?<!\\*)\\*(?!\\*)(?=\\S)([^*\\n]+?)(?<=\\S)\\*(?!\\*)", trait: .italic),
            InlinePattern(pattern: "(?<!\\w)_(?!_)(?=\\S)([^_\\n]+?)(?<=\\S)_(?!\\w)", trait: .italic)
        ]

        private static let inlineMathRegex = try! NSRegularExpression(
            pattern: #"(?<!\$)\$(?!\$)([^$\n]+?)(?<!\\)\$(?!\$)"#
        )

        private func autoformatInlineMarkdown(in textView: BlockTextView, storage: NSTextStorage) {
            guard textView.selectedRange().length == 0 else { return }

            var cursor = textView.selectedRange().location
            var didChange = false

            for pattern in Self.inlinePatterns {
                let result = apply(pattern: pattern, storage: storage, cursor: cursor)
                cursor = result.cursor
                didChange = didChange || result.changed
            }

            guard didChange else { return }

            textView.setSelectedRange(NSRange(location: min(cursor, storage.length), length: 0))
            textView.typingAttributes = defaultTypingAttributes(
                font: BlockTypography.font(for: lastType ?? .paragraph),
                color: BlockTypography.color(for: lastType ?? .paragraph),
                paragraphStyle: BlockTypography.paragraphStyle(for: lastType ?? .paragraph, justified: lastJustified)
            )
            textView.needsDisplay = true
            container?.invalidateIntrinsicContentSizeIfHeightChanged()
        }

        private func autoformatInlineMath(in textView: BlockTextView, storage: NSTextStorage) {
            guard textView.selectedRange().length == 0 else { return }
            let source = storage.string
            guard source.contains("$") else { return }

            let regex = Self.inlineMathRegex
            let nsSource = source as NSString
            let matches = regex.matches(in: source, range: NSRange(location: 0, length: nsSource.length))
            guard !matches.isEmpty else { return }

            let type = lastType ?? .paragraph
            let baseFont = BlockTypography.font(for: type)
            let color = BlockTypography.color(for: type)
            let paragraphStyle = BlockTypography.paragraphStyle(for: type, justified: lastJustified)
            var cursor = textView.selectedRange().location

            for match in matches.reversed() {
                guard match.numberOfRanges >= 2 else { continue }
                let latex = nsSource.substring(with: match.range(at: 1))
                let replacement = RichText(runs: [RichText.Run(text: "", math: latex)]).attributedString(
                    baseFont: baseFont,
                    color: color,
                    paragraphStyle: paragraphStyle,
                    allowsInlineStyles: true
                )
                guard replacement.length == 1,
                      replacement.attribute(.luminotesMath, at: 0, effectiveRange: nil) != nil else {
                    continue
                }

                let matchEnd = match.range.location + match.range.length
                let replacementLength = replacement.length
                if cursor >= matchEnd {
                    cursor += replacementLength - match.range.length
                } else if cursor > match.range.location {
                    cursor = match.range.location + replacementLength
                }

                storage.replaceCharacters(in: match.range, with: replacement)
            }

            textView.setSelectedRange(NSRange(location: min(max(cursor, 0), storage.length), length: 0))
            textView.typingAttributes = defaultTypingAttributes(
                font: baseFont,
                color: color,
                paragraphStyle: paragraphStyle
            )
            textView.needsDisplay = true
            container?.invalidateIntrinsicContentSizeIfHeightChanged()
        }

        private func apply(
            pattern: InlinePattern,
            storage: NSTextStorage,
            cursor: Int
        ) -> (cursor: Int, changed: Bool) {
            let text = storage.string as NSString
            let matches = pattern.regex.matches(
                in: storage.string,
                range: NSRange(location: 0, length: text.length)
            )
            guard !matches.isEmpty else { return (cursor, false) }

            var newCursor = cursor
            var removedBeforeCursor = 0
            var changed = false

            for match in matches.reversed() {
                guard match.numberOfRanges >= 2 else { continue }
                let contentRange = match.range(at: 1)
                guard contentRange.location != NSNotFound, contentRange.length > 0 else { continue }

                let openingLength = contentRange.location - match.range.location
                let closingLength = (match.range.location + match.range.length) - (contentRange.location + contentRange.length)
                let matchEnd = match.range.location + match.range.length
                let contentEnd = contentRange.location + contentRange.length

                if cursor >= matchEnd {
                    removedBeforeCursor += openingLength + closingLength
                } else if cursor > contentEnd {
                    newCursor = contentEnd - openingLength
                } else if cursor > contentRange.location {
                    removedBeforeCursor += openingLength
                }

                if pattern.isLink {
                    applyLink(
                        to: contentRange,
                        url: text.substring(with: match.range(at: 2)),
                        storage: storage
                    )
                } else if let trait = pattern.trait {
                    applyTrait(trait, add: true, range: contentRange)
                }

                if closingLength > 0 {
                    storage.deleteCharacters(
                        in: NSRange(
                            location: contentRange.location + contentRange.length,
                            length: closingLength
                        )
                    )
                }
                if openingLength > 0 {
                    storage.deleteCharacters(
                        in: NSRange(location: match.range.location, length: openingLength)
                    )
                }

                changed = true
            }

            return (max(0, newCursor - removedBeforeCursor), changed)
        }

        private func applyLink(to range: NSRange, url: String, storage: NSTextStorage) {
            guard let linkURL = URL(string: url) else { return }
            let safe = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            guard safe.length > 0 else { return }

            storage.beginEditing()
            storage.enumerateAttributes(in: safe, options: []) { attributes, subrange, _ in
                var updated = attributes
                updated[.link] = linkURL
                updated[.foregroundColor] = NSColor.controlAccentColor
                updated[.underlineStyle] = NSUnderlineStyle.single.rawValue
                storage.setAttributes(updated, range: subrange)
            }
            storage.endEditing()
        }

        // MARK: - Slash menu

        private func currentSlashContext() -> (range: NSRange, query: String)? {
            guard let textView else { return nil }
            let nsText = textView.string as NSString
            let caret = min(textView.selectedRange().location, nsText.length)
            guard caret > 0 else { return nil }

            // A slash command cannot span lines, so scan only the current line.
            // This avoids copying the whole prefix to a substring on every
            // selection change.
            let lineStart = nsText.lineRange(for: NSRange(location: caret, length: 0)).location
            guard caret > lineStart else { return nil }

            let slashRange = nsText.range(
                of: "/",
                options: .backwards,
                range: NSRange(location: lineStart, length: caret - lineStart)
            )
            guard slashRange.location != NSNotFound else { return nil }
            let slashLocation = slashRange.location

            if slashLocation > lineStart {
                let previous = nsText.substring(with: NSRange(location: slashLocation - 1, length: 1))
                if !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return nil
                }
            }

            let queryLength = caret - slashLocation - 1
            guard queryLength >= 0 else { return nil }
            let query = nsText.substring(with: NSRange(location: slashLocation + 1, length: queryLength))
            if query.contains(where: { $0.isWhitespace || $0.isNewline }) {
                return nil
            }

            return (NSRange(location: slashLocation, length: caret - slashLocation), query)
        }

        private func updateSlashContext() {
            if lastType == .code || lastType == .math {
                suppressedSlashLocation = nil
                viewModel.closeSlashMenu(blockID: blockID)
                return
            }

            guard let context = currentSlashContext() else {
                suppressedSlashLocation = nil
                viewModel.closeSlashMenu(blockID: blockID)
                return
            }

            if let suppressedSlashLocation,
               suppressedSlashLocation == context.range.location {
                return
            }

            suppressedSlashLocation = nil
            viewModel.updateSlashMenu(blockID: blockID, range: context.range, query: context.query)
        }
    }
}

final class BlockTextView: NSTextView {
    var placeholder: String?
    var baseFont: NSFont = .systemFont(ofSize: 16)
    var onKeyDown: ((NSEvent) -> Bool)?
    var onMathAttachmentClick: ((Int, String) -> Bool)?
    var onLinkClick: ((URL) -> Bool)?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        guard accepted else { return false }

        for other in BlockTextRegistry.shared.allTextViews where other !== self {
            other.clearInactiveSelection()
        }
        // The placeholder is only drawn while this view is first responder.
        // Focus can arrive after the view's initial draw, so repaint here or an
        // already-empty block would keep the stale, placeholder-free drawing.
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        guard resigned else { return false }
        clearInactiveSelection()
        return true
    }

    private func clearInactiveSelection() {
        setSelectedRange(
            NSRange(location: 0, length: 0),
            affinity: .downstream,
            stillSelecting: false
        )
        isSelectable = false
        isSelectable = true
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if let storage = textStorage,
           let layoutManager,
           let textContainer {
            let point = convert(event.locationInWindow, from: nil)
            let containerPoint = NSPoint(
                x: point.x - textContainerInset.width,
                y: point.y - textContainerInset.height
            )
            let index = layoutManager.characterIndex(
                for: containerPoint,
                in: textContainer,
                fractionOfDistanceBetweenInsertionPoints: nil
            )

            if index < storage.length {
                if event.modifierFlags.contains(.command),
                   let url = storage.attribute(.link, at: index, effectiveRange: nil) as? URL,
                   onLinkClick?(url) == true {
                    return
                }

                if let onMathAttachmentClick,
                   let latex = storage.attribute(.luminotesMath, at: index, effectiveRange: nil) as? String,
                   onMathAttachmentClick(index, latex) {
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard string.isEmpty,
              let placeholder,
              !placeholder.isEmpty,
              window?.firstResponder === self else {
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: NSColor.luminotesTertiaryText
        ]
        let origin = NSPoint(
            x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
            y: textContainerInset.height
        )
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }
}

@MainActor
final class BlockTextRegistry {
    static let shared = BlockTextRegistry()

    private let views = NSHashTable<BlockTextView>.weakObjects()

    func register(_ view: BlockTextView) {
        views.add(view)
    }

    var allTextViews: [BlockTextView] {
        views.allObjects.filter { $0.window != nil }
    }
}

final class BlockTextContainerView: NSView {
    let textView: BlockTextView
    var blockID: UUID?
    var minimumHeight: CGFloat = 26
    /// Layout inputs mirrored from the model by the coordinator. They are only
    /// committed when text is applied, so they always describe the attributed
    /// string currently in `textView`.
    var blockType: BlockType = .paragraph
    var blockIndent = 0
    var bodyFontSize = 16.0
    var lineSpacing = 4.0
    var justified = true
    var colorSchemeIsDark = false
    private var cachedHeight: CGFloat = 0
    private var cachedWidth: CGFloat = 0
    private var heightDirty = true

    init(textView: BlockTextView) {
        self.textView = textView
        super.init(frame: .zero)
        addSubview(textView)
        BlockTextRegistry.shared.register(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        let width = bounds.width > 1 ? bounds.width : 640
        return NSSize(width: NSView.noIntrinsicMetric, height: requiredHeight(for: width))
    }

    override func invalidateIntrinsicContentSize() {
        heightDirty = true
        super.invalidateIntrinsicContentSize()
    }

    /// Keystrokes usually don't reflow a block, so measure first and only tell
    /// SwiftUI to relayout the row when the height really changed.
    @discardableResult
    func invalidateIntrinsicContentSizeIfHeightChanged() -> Bool {
        let width = bounds.width > 1
            ? bounds.width
            : (cachedWidth > 1 ? cachedWidth : 640)
        let previousHeight = cachedHeight
        heightDirty = true
        let newHeight = requiredHeight(for: width)
        guard abs(newHeight - previousHeight) > 0.5 else { return false }
        super.invalidateIntrinsicContentSize()
        return true
    }

    override func layout() {
        super.layout()
        let width = max(bounds.width, 1)
        let widthChanged = abs(textView.frame.width - width) > 0.25
        if widthChanged || abs(textView.frame.height - bounds.height) > 0.25 {
            textView.frame = NSRect(x: 0, y: 0, width: width, height: max(bounds.height, 1))
            if widthChanged {
                invalidateIntrinsicContentSize()
            }
        }
    }

    /// Height is measured in two layers: this instance's `cachedWidth`/
    /// `cachedHeight` short-circuit repeated calls, and `BlockHeightCache`
    /// survives view teardown so a row that scrolls back in does not have to
    /// lay its text out again. The process-wide entry stores the *unclamped*
    /// measured height; `minimumHeight` is applied on every read so entries are
    /// shared safely between rows with different minimums.
    func requiredHeight(for width: CGFloat) -> CGFloat {
        let safeWidth = max(width, 1)
        if !heightDirty, abs(safeWidth - cachedWidth) < 0.5 {
            return cachedHeight
        }

        // The key is derived from the live text storage, not from the model,
        // so it also tracks debounced keystrokes that have not been published
        // yet. A hit therefore cannot return a stale height for edited text.
        // Hashing the text is linear in block length but far cheaper than
        // `ensureLayout`; a hit also leaves the text view's frame alone because
        // `layout()` sizes it once SwiftUI assigns the container's frame.
        let key = heightCacheKey(for: safeWidth)
        if let usedHeight = BlockHeightCache.shared.height(for: key) {
            let height = max(minimumHeight, usedHeight)
            cachedWidth = safeWidth
            cachedHeight = height
            heightDirty = false
            return height
        }

        textView.frame.size.width = safeWidth
        textView.textContainer?.containerSize = NSSize(width: safeWidth, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true

        let usedHeight: CGFloat
        if let layoutManager = textView.layoutManager,
           let textContainer = textView.textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            usedHeight = ceil(used.height + textView.textContainerInset.height * 2)
        } else {
            usedHeight = textView.textContainerInset.height * 2 + 18
        }
        BlockHeightCache.shared.store(usedHeight, for: key)

        cachedWidth = safeWidth
        cachedHeight = max(minimumHeight, usedHeight)
        heightDirty = false
        return cachedHeight
    }

    /// Cheap content identity for the height cache. The plain string is hashed
    /// plus every attribute that can change line layout: per-run fonts (inline
    /// bold/italic/code), paragraph style, and math attachment bounds. Colour,
    /// underline, and links are intentionally omitted because they do not
    /// affect line breaking or line height. If a new layout-affecting attribute
    /// is ever introduced, it must be mixed in here as well.
    private func heightCacheKey(for width: CGFloat) -> BlockHeightKey {
        var hasher = Hasher()
        let text = textView.textStorage?.string ?? ""
        hasher.combine(text)
        if let storage = textView.textStorage, storage.length > 0 {
            storage.enumerateAttributes(
                in: NSRange(location: 0, length: storage.length),
                options: []
            ) { attributes, _, _ in
                if let latex = attributes[.luminotesMath] as? String {
                    hasher.combine(latex)
                }
                if let font = attributes[.font] as? NSFont {
                    hasher.combine(font.fontName)
                    hasher.combine(Double(font.pointSize))
                    hasher.combine(font.fontDescriptor.symbolicTraits.rawValue)
                }
                if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
                    hasher.combine(Double(style.lineSpacing))
                    hasher.combine(style.alignment.rawValue)
                    hasher.combine(Double(style.hyphenationFactor))
                }
                if let attachment = attributes[.attachment] as? NSTextAttachment {
                    hasher.combine(Double(attachment.bounds.width))
                    hasher.combine(Double(attachment.bounds.height))
                    hasher.combine(Double(attachment.bounds.origin.y))
                }
            }
        }

        return BlockHeightKey(
            contentHash: UInt64(bitPattern: Int64(hasher.finalize())),
            contentUTF16Length: text.utf16.count,
            blockType: blockType.rawValue,
            indent: blockIndent,
            // Half-point buckets match the container's existing 0.5pt
            // tolerance. An unbounded proposal cannot be bucketed, and points
            // beyond 10M never wrap, so they share the unbounded bucket.
            widthBucket: width.isFinite
                ? Int((min(width, 10_000_000) * 2).rounded())
                : Int.max,
            bodyFontSize: bodyFontSize,
            lineSpacing: lineSpacing,
            colorSchemeIsDark: colorSchemeIsDark,
            justified: justified,
            appearance: NSApp?.effectiveAppearance.name.rawValue ?? "none",
            containerInset: Double(textView.textContainerInset.height)
        )
    }
}

// MARK: - Realization caches

/// Identity plus layout inputs for a measured block height. `contentHash` and
/// `contentUTF16Length` come from the text view's current text storage; the
/// rest disambiguate the non-text layout inputs. `Hasher` is per-process seeded,
/// which is sufficient for an in-memory cache (entries never outlive the app).
private struct BlockHeightKey: Hashable {
    let contentHash: UInt64
    let contentUTF16Length: Int
    let blockType: String
    let indent: Int
    let widthBucket: Int
    let bodyFontSize: Double
    let lineSpacing: Double
    let colorSchemeIsDark: Bool
    let justified: Bool
    let appearance: String
    let containerInset: Double
}

/// Bounded FIFO cache of measured heights. Entries hold the height *before* the
/// row's `minimumHeight` clamp so rows of different types can share them.
/// Main-thread only: all callers are NSView/Coordinator code.
private final class BlockHeightCache {
    static let shared = BlockHeightCache()

    private let limit = 4096
    private var entries: [BlockHeightKey: CGFloat] = [:]
    private var fifo: [BlockHeightKey] = []
    private var nextSlot = 0

    func height(for key: BlockHeightKey) -> CGFloat? {
        entries[key]
    }

    func store(_ height: CGFloat, for key: BlockHeightKey) {
        if entries[key] != nil {
            // Refresh in place; the FIFO slot still points at this key.
            entries[key] = height
            return
        }
        if fifo.count < limit {
            fifo.append(key)
        } else {
            entries.removeValue(forKey: fifo[nextSlot])
            fifo[nextSlot] = key
            nextSlot = (nextSlot + 1) % limit
        }
        entries[key] = height
    }
}

/// Bounded cache of attributed strings built from a block's `RichText`.
///
/// The key covers everything `RichText.attributedString(baseFont:color:
/// paragraphStyle:allowsInlineStyles:)` reads: the full run list (text, styles,
/// links, LaTeX), the block type (font family/weight, inline styles, colour),
/// body font size, line spacing, justification, colour scheme, and the effective
/// appearance (math images are rasterized for the current appearance). Indent
/// and container width are deliberately excluded because they do not affect the
/// attributed string. Entries are content-addressed, so sharing one between two
/// identical blocks is safe; a hit is additionally verified against the exact
/// string the text view expects, so a hash collision can never hand a block
/// another block's text. Callers must derive `baseFont`, `color`, and
/// `paragraphStyle` from the same `type`/`fontSize`/`lineSpacing`/`justified`
/// inputs that are passed here.
private final class BlockAttributedStringCache {
    static let shared = BlockAttributedStringCache()

    private static let version = 1
    private let cache = NSCache<NSString, NSAttributedString>()

    private init() {
        cache.countLimit = 4096
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    @MainActor
    func attributedString(
        for text: RichText,
        type: BlockType,
        baseFont: NSFont,
        color: NSColor,
        paragraphStyle: NSParagraphStyle,
        fontSize: Double,
        lineSpacing: Double,
        justified: Bool,
        colorSchemeIsDark: Bool
    ) -> NSAttributedString {
        let key = Self.key(
            for: text,
            type: type,
            fontSize: fontSize,
            lineSpacing: lineSpacing,
            justified: justified,
            colorSchemeIsDark: colorSchemeIsDark
        )
        let expectedString = Self.layoutString(
            for: text,
            allowsInlineStyles: type.supportsInlineStyles
        )
        if let cached = cache.object(forKey: key), cached.string == expectedString {
            return cached
        }

        let built = text.attributedString(
            baseFont: baseFont,
            color: color,
            paragraphStyle: paragraphStyle,
            allowsInlineStyles: type.supportsInlineStyles
        )
        cache.setObject(built, forKey: key, cost: built.length)
        return built
    }

    private static func key(
        for text: RichText,
        type: BlockType,
        fontSize: Double,
        lineSpacing: Double,
        justified: Bool,
        colorSchemeIsDark: Bool
    ) -> NSString {
        var hasher = Hasher()
        hasher.combine(text)
        let hash = UInt64(bitPattern: Int64(hasher.finalize()))
        let appearance = NSApp?.effectiveAppearance.name.rawValue ?? "none"
        return "\(version)|\(hash)|\(text.utf16Count)|\(type.rawValue)|\(fontSize)|\(lineSpacing)|\(justified)|\(colorSchemeIsDark)|\(appearance)" as NSString
    }

    /// Mirrors what `RichText.attributedString` puts in the result's `string`:
    /// inline math becomes a single attachment character. (If the math renderer
    /// cannot rasterize an expression the builder falls back to literal text;
    /// the verification then fails and the entry is rebuilt, which keeps that
    /// rare case correct rather than fast.)
    private static func layoutString(for text: RichText, allowsInlineStyles: Bool) -> String {
        var result = ""
        for run in text.runs {
            if allowsInlineStyles, let latex = run.math, !latex.isEmpty {
                result.append("\u{FFFC}")
                continue
            }
            guard !run.text.isEmpty else { continue }
            result.append(run.text)
        }
        return result
    }
}
