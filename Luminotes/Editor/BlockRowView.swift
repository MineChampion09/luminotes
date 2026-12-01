import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BlockRowView: View, Equatable {
    let viewModel: EditorViewModel
    let block: Block
    let number: Int?
    let slashMenu: SlashMenuState?
    let dropBefore: Bool
    let focusRequest: FocusRequest?

    @State private var isHovering = false

    private var isMenuOpen: Bool {
        slashMenu != nil
    }

    static func == (lhs: BlockRowView, rhs: BlockRowView) -> Bool {
        lhs.block == rhs.block &&
            lhs.number == rhs.number &&
            lhs.slashMenu == rhs.slashMenu &&
            lhs.dropBefore == rhs.dropBefore &&
            lhs.focusRequest == rhs.focusRequest &&
            lhs.viewModel === rhs.viewModel
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            gutter
                .frame(width: 58, alignment: .leading)
                .padding(.top, 1)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(
            EdgeInsets(
                top: topPadding,
                leading: CGFloat(block.indent) * 26,
                bottom: bottomPadding,
                trailing: 0
            )
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .overlay(alignment: .top) {
            if dropBefore {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .offset(y: -2)
                    .transition(.opacity)
            }
        }
        .background(BlockFrameReporter(blockID: block.id))
        .overlay(alignment: .topLeading) {
            if let slashMenu {
                SlashMenuOverlay(viewModel: viewModel, menu: slashMenu)
            }
        }
        .contextMenu {
            Menu("Turn into") {
                ForEach(BlockType.allCases.filter { $0 != .pdf && $0 != .database }) { type in
                    Button {
                        viewModel.turnInto(block.id, type: type)
                    } label: {
                        Label(type.title, systemImage: type.icon)
                    }
                }
            }
            Divider()
            Button {
                viewModel.duplicateBlock(block.id)
            } label: {
                Label("Duplicate", systemImage: "square.on.square")
            }
            Button(role: .destructive) {
                viewModel.deleteBlock(block.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .onDrop(
            of: [.text, .fileURL, .url],
            delegate: BlockDropDelegate(
                targetID: block.id,
                viewModel: viewModel,
                dropTarget: Binding(
                    get: { viewModel.dropTarget },
                    set: { viewModel.dropTarget = $0 }
                )
            )
        )
    }

    private var topPadding: CGFloat {
        switch block.type {
        case .divider, .image, .pdf, .mermaid, .table, .database:
            return 8
        default:
            return BlockTypography.topPadding(for: block.type)
        }
    }

    private var bottomPadding: CGFloat {
        switch block.type {
        case .table, .database:
            // The glass surface casts slightly below its layout frame; keep
            // enough room so the next block never overlaps its edge.
            return 16
        case .divider, .image, .pdf, .mermaid:
            return 8
        default:
            return BlockTypography.bottomPadding(for: block.type)
        }
    }

    private var gutter: some View {
        HStack(spacing: 1) {
            if isHovering || isMenuOpen {
                Menu {
                    ForEach(BlockType.allCases.filter { $0 != .pdf && $0 != .database }) { type in
                        Button {
                            viewModel.insertBlock(after: block.id, type: type)
                        } label: {
                            Label(type.title, systemImage: type.icon)
                        }
                    }
                    Divider()
                    Button {
                        viewModel.duplicateBlock(block.id)
                    } label: {
                        Label("Duplicate block", systemImage: "square.on.square")
                    }
                    Button(role: .destructive) {
                        viewModel.deleteBlock(block.id)
                    } label: {
                        Label("Delete block", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.secondaryText)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .pointingHandCursor()
                .menuIndicator(.hidden)
                .help("Insert block")

                if block.type == .table {
                    TableOptionsMenu(viewModel: viewModel, block: block)
                }
            }

            SixDotHandle()
                    .frame(width: 16, height: 24)
                    .contentShape(Rectangle())
                    .onDrag {
                        let ids = viewModel.dragBlockIDs(from: block.id)
                        if ids.count <= 1 {
                            viewModel.clearBlockSelection()
                        }
                        return NSItemProvider(
                            object: ids.map(\.uuidString).joined(separator: ",") as NSString
                        )
                    } preview: {
                        let dragIDs = viewModel.dragBlockIDs(from: block.id)
                        HStack(spacing: 7) {
                            Image(systemName: dragIDs.count > 1 ? "square.stack.3d.up" : block.type.icon)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.secondaryText)
                            Text(
                                dragIDs.count > 1
                                    ? "\(dragIDs.count) blocks"
                                    : (block.text.plainText.isEmpty ? block.type.title : block.text.plainText)
                            )
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        }
                        .frame(maxWidth: 320, alignment: .leading)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Palette.menu)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Palette.border, lineWidth: 1)
                        )
                        .luminotesShadow()
                    }
                    .openHandCursor()
                    .help("Drag to move")
                    .opacity(isHovering || isMenuOpen ? 1 : 0)
                    .allowsHitTesting(isHovering || isMenuOpen)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch block.type {
        case .divider:
            DividerBlockView()

        case .code:
            CodeBlockView(viewModel: viewModel, block: block, focusRequest: focusRequest)

        case .math:
            MathBlockView(viewModel: viewModel, block: block)

        case .image:
            ImageBlockView(viewModel: viewModel, block: block)

        case .pdf:
            PDFBlockView(viewModel: viewModel, block: block)

        case .mermaid:
            MermaidBlockView(viewModel: viewModel, block: block)

        case .table:
            TableBlockView(viewModel: viewModel, block: block)

        case .database:
            DatabaseBlockView(viewModel: viewModel, block: block)

        default:
            textBlock
        }
    }

    private var editor: some View {
        RichTextEditor(
            viewModel: viewModel,
            block: block,
            placeholder: block.placeholder,
            minHeight: BlockTypography.minHeight(for: block.type),
            focusRequest: focusRequest
        )
    }

    /// Text blocks all share one editor identity. Accessories (bullets,
    /// checkboxes, and quote rules) are drawn as overlays instead of siblings,
    /// so changing a block's type doesn't recreate its text view.
    @ViewBuilder
    private var textBlock: some View {
        if isPlainTextBlock {
            editor
        } else {
            editor
                .padding(.leading, textLeadingPadding)
                .padding(.trailing, block.type == .callout ? 14 : 0)
                .padding(.vertical, block.type == .callout ? 10 : 0)
                .background(calloutBackground)
                .overlay(alignment: .topLeading) {
                    textAccessory
                }
                .overlay(calloutBorder)
                .opacity(block.type == .todo && block.checked ? 0.5 : 1)
        }
    }

    private var isPlainTextBlock: Bool {
        switch block.type {
        case .paragraph, .heading1, .heading2, .heading3, .heading4, .heading5, .heading6:
            return true
        default:
            return false
        }
    }

    private var textLeadingPadding: CGFloat {
        switch block.type {
        case .callout: return 14
        case .quote: return 16
        case .bulletedList, .numberedList, .todo, .toggle: return 24
        default: return 0
        }
    }

    @ViewBuilder
    private var calloutBackground: some View {
        if block.type == .callout {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Palette.callout)
        }
    }

    @ViewBuilder
    private var calloutBorder: some View {
        if block.type == .callout {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Palette.border, lineWidth: 1)
        }
    }

    @ViewBuilder
    private var textAccessory: some View {
        switch block.type {
        case .quote:
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Palette.primaryText.opacity(0.55))
                .frame(width: 3)
                .frame(maxHeight: .infinity)
                .padding(.vertical, 1)

        case .bulletedList:
            Text("•")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.primaryText.opacity(0.82))
                .frame(width: 20, alignment: .leading)
                .padding(.top, 2)

        case .numberedList:
            Text("\(number ?? 1).")
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(Palette.secondaryText)
                .monospacedDigit()
                .frame(width: 20, alignment: .trailing)
                .padding(.top, 3)

        case .todo:
            Button {
                viewModel.toggleTodo(block.id)
            } label: {
                Image(systemName: block.checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundStyle(block.checked ? Color.accentColor : Palette.secondaryText)
                    .frame(width: 20, height: 22, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
            .padding(.top, 1)

        case .toggle:
            Button {
                viewModel.toggleCollapsed(block.id)
            } label: {
                Image(systemName: block.collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(width: 20, height: 22, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
            .padding(.top, 1)

        default:
            EmptyView()
        }
    }

}

/// Positions the slash menu next to the row that owns it. The old
/// implementation tracked every realized row's frame through a preference so
/// this overlay could live at the editor level; anchoring it to the owning row
/// keeps the same visual placement without any per-row preference traffic.
private struct SlashMenuOverlay: View {
    let viewModel: EditorViewModel
    let menu: SlashMenuState

    @Environment(\.editorViewportSize) private var viewportSize

    private static let menuWidth: CGFloat = 326
    private static let maxMenuContentHeight: CGFloat = 342
    private static let viewportPadding: CGFloat = 8
    private static let rowGap: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            let rowFrame = proxy.frame(in: .named("EditorViewport"))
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
            .offset(x: x - rowFrame.minX, y: y - rowFrame.minY)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }
}

private struct DividerBlockView: View {
    var body: some View {
        Rectangle()
            .fill(Palette.border)
            .frame(height: 1)
            .padding(.vertical, 10)
    }
}

private struct CodeBlockView: View {
    let viewModel: EditorViewModel
    let block: Block
    let focusRequest: FocusRequest?
    @State private var isHovering = false
    @State private var copied = false

    private let languages = ["Plain Text", "Swift", "JavaScript", "TypeScript", "Python", "SQL", "JSON", "Bash", "HTML", "CSS", "Markdown"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(languages, id: \.self) { language in
                        Button(language) {
                            viewModel.setCodeLanguage(block.id, language: language == "Plain Text" ? "" : language)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(block.codeLanguage.isEmpty ? "Plain Text" : block.codeLanguage)
                            .font(.system(size: 10.5, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Palette.hover)
                    )
                }
                .menuStyle(.borderlessButton)
                .pointingHandCursor()
                .menuIndicator(.hidden)

                Spacer()

                if isHovering {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(block.text.plainText, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_200_000_000)
                            copied = false
                        }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.secondaryText)
                    }
                    .buttonStyle(.plainPointer)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 31)

            Rectangle()
                .fill(Palette.border)
                .frame(height: 1)

            RichTextEditor(
                viewModel: viewModel,
                block: block,
                placeholder: "Code",
                minHeight: 34,
                focusRequest: focusRequest
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
        }
        .opaquePanel(cornerRadius: 8, fill: Palette.code)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHovering = hovering
            }
        }
    }
}

private struct ImageBlockView: View {
    let viewModel: EditorViewModel
    let block: Block
    @State private var image: NSImage?
    @State private var isViewingImage = false
    @State private var loadToken = UUID()
    @State private var resolvedURL: URL?

    private static let imageCache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 24
        return cache
    }()

    var body: some View {
        VStack(spacing: 0) {
            header

            Rectangle()
                .fill(Palette.border)
                .frame(height: 1)

            imageContent
        }
        .opaquePanel(cornerRadius: 8, fill: Palette.code)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onAppear(perform: reloadImage)
        .onChange(of: block.imageAsset) { _, _ in
            reloadImage()
        }
        .onChange(of: block.imagePath) { _, _ in
            reloadImage()
        }
        .onChange(of: viewModel.projectFiles) { _, _ in
            // The view model's lookup cache is cleared when project files
            // refresh, so a previously unresolved path may now resolve.
            reloadImage()
        }
        .onDisappear {
            loadToken = UUID()
            image = nil
        }
        .sheet(isPresented: $isViewingImage) {
            if let image {
                ImageViewer(image: image, title: imageTitle)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.secondaryText)

            Text(imageTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.primaryText)
                .lineLimit(1)

            Spacer()

            if image != nil {
                headerButton(
                    "arrow.up.left.and.arrow.down.right",
                    help: "Open image viewer"
                ) {
                    isViewingImage = true
                }

                headerButton(
                    "arrow.triangle.2.circlepath",
                    help: "Replace image"
                ) {
                    viewModel.chooseImage(for: block.id)
                }

                headerButton("trash", help: "Remove image") {
                    viewModel.removeImage(from: block.id)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
    }

    @ViewBuilder
    private var imageContent: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .frame(maxHeight: 440)
                .background(Palette.page)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    isViewingImage = true
                }
        } else {
            Button {
                viewModel.chooseImage(for: block.id)
            } label: {
                VStack(spacing: 7) {
                    Image(systemName: "photo")
                        .font(.system(size: 21, weight: .light))
                    Text("Choose an image")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity)
                .frame(height: 128)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
        }
    }

    private var imageTitle: String {
        resolvedURL?.lastPathComponent ?? "Image"
    }

    private func headerButton(
        _ icon: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plainPointer)
        .help(help)
    }

    /// Resolve the URL once per appearance/change instead of on every body
    /// pass, then load the image from the resolved location.
    private func reloadImage() {
        let url = viewModel.imageURL(for: block)
        resolvedURL = url
        loadImage(from: url)
    }

    private func loadImage(from url: URL?) {
        let token = UUID()
        loadToken = token

        guard let url else {
            image = nil
            return
        }

        let cacheKey = url as NSURL
        if let cached = Self.imageCache.object(forKey: cacheKey) {
            image = cached
            return
        }

        image = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = NSImage(contentsOf: url)

            DispatchQueue.main.async {
                guard loadToken == token else { return }
                if let loaded {
                    Self.imageCache.setObject(loaded, forKey: cacheKey)
                }
                image = loaded
            }
        }
    }
}

private enum TableLayoutMode: String {
    case fillWidth
    case fitContent
}

/// Memoizes `.fitContent` column widths. Measuring every cell with
/// `NSString.size(withAttributes:)` on each body pass is expensive, so keep the
/// last result keyed by the table content and the available width.
private final class TableColumnWidthCache {
    private var table: TableData?
    private var columns = 0
    private var usableWidth: CGFloat = 0
    private var widths: [CGFloat]?

    func cachedWidths(
        for table: TableData,
        columns: Int,
        usableWidth: CGFloat
    ) -> [CGFloat]? {
        guard self.table == table,
              self.columns == columns,
              self.usableWidth == usableWidth else {
            return nil
        }
        return widths
    }

    func store(
        _ widths: [CGFloat],
        for table: TableData,
        columns: Int,
        usableWidth: CGFloat
    ) {
        self.table = table
        self.columns = columns
        self.usableWidth = usableWidth
        self.widths = widths
    }
}

private final class TableRowHeightCache {
    private var table: TableData?
    private var widths: [CGFloat] = []
    private var heights: [CGFloat] = []

    func cachedHeights(for table: TableData, widths: [CGFloat]) -> [CGFloat]? {
        guard self.table == table, self.widths == widths else { return nil }
        return heights
    }

    func store(_ heights: [CGFloat], for table: TableData, widths: [CGFloat]) {
        self.table = table
        self.widths = widths
        self.heights = heights
    }
}

@MainActor
private enum TableCellMetrics {
    static let horizontalPadding: CGFloat = 18
    static let verticalPadding: CGFloat = 14
    static let minimumHeight: CGFloat = 29

    static func hasInlineFormatting(_ text: String) -> Bool {
        text.contains("$")
            || text.contains("*")
            || text.contains("_")
            || text.contains("`")
            || text.contains("~")
            || text.contains("[[")
            || text.contains("](")
    }

    static func height(for text: String, cellWidth: CGFloat, isHeader: Bool) -> CGFloat {
        let contentWidth = max(cellWidth - horizontalPadding, 1)
        let font = NSFont.systemFont(ofSize: 12.5, weight: isHeader ? .semibold : .regular)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 0

        let plainHeight = (text as NSString).boundingRect(
            with: NSSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraphStyle]
        ).height

        var renderedHeight: CGFloat = 0
        if hasInlineFormatting(text) {
            let attributed = MarkdownParser.parseInline(text).attributedString(
                baseFont: font,
                color: .luminotesPrimaryText,
                paragraphStyle: paragraphStyle,
                allowsInlineStyles: true,
                mathDisplayStyle: true
            )
            renderedHeight = measuredHeight(attributed, width: contentWidth)
        }

        return max(ceil(max(plainHeight, renderedHeight)) + verticalPadding, minimumHeight)
    }

    private static func measuredHeight(_ attributed: NSAttributedString, width: CGFloat) -> CGFloat {
        let textContainer = NSTextContainer(
            size: NSSize(width: width, height: .greatestFiniteMagnitude)
        )
        textContainer.lineFragmentPadding = 0

        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(textContainer)

        let storage = NSTextStorage(attributedString: attributed)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: textContainer)

        return ceil(layoutManager.usedRect(for: textContainer).height)
    }
}

private struct TableBlockView: View {
    let viewModel: EditorViewModel
    let block: Block

    @AppStorage("Luminotes.tableLayoutMode") private var layoutMode: TableLayoutMode = .fillWidth
    @State private var availableWidth: CGFloat = 0
    @State private var widthCache = TableColumnWidthCache()
    @State private var heightCache = TableRowHeightCache()

    private var table: TableData {
        block.table ?? TableData()
    }

    private var columns: Int {
        max(table.columnCount, 1)
    }

    private var usableWidth: CGFloat {
        max(availableWidth > 80 ? availableWidth : 680, 180)
    }

    private var columnWidths: [CGFloat] {
        let count = columns
        guard count > 0 else { return [] }

        let dividers = CGFloat(max(count - 1, 0))
        let available = max(usableWidth - dividers, 0)

        switch layoutMode {
        case .fillWidth:
            let width = max(available / CGFloat(count), 96)
            return Array(repeating: width, count: count)

        case .fitContent:
            let table = table
            let usableWidth = usableWidth
            if let cached = widthCache.cachedWidths(
                for: table,
                columns: count,
                usableWidth: usableWidth
            ) {
                return cached
            }

            let widths = (0..<count).map { column in
                let contentWidth = table.rows.enumerated().reduce(CGFloat(0)) { result, entry in
                    let (row, cells) = entry
                    let text = column < cells.count ? cells[column] : ""
                    let font = NSFont.systemFont(
                        ofSize: 12.5,
                        weight: row == 0 ? .semibold : .regular
                    )
                    let widestLine = text
                        .components(separatedBy: .newlines)
                        .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
                        .max() ?? 0
                    return max(result, widestLine)
                }
                return min(max(contentWidth + 28, 96), usableWidth)
            }
            widthCache.store(widths, for: table, columns: count, usableWidth: usableWidth)
            return widths
        }
    }

    private func rowHeights(for widths: [CGFloat]) -> [CGFloat] {
        if let cached = heightCache.cachedHeights(for: table, widths: widths) {
            return cached
        }

        let heights = (0..<table.rowCount).map { row in
            (0..<columns).reduce(CGFloat(0)) { result, column in
                let width = widths.indices.contains(column) ? widths[column] : 120
                let text = cellText(row: row, column: column)
                return max(
                    result,
                    TableCellMetrics.height(
                        for: text,
                        cellWidth: width,
                        isHeader: row == 0
                    )
                )
            }
        }
        heightCache.store(heights, for: table, widths: widths)
        return heights
    }

    private func cellText(row: Int, column: Int) -> String {
        guard table.rows.indices.contains(row),
              table.rows[row].indices.contains(column) else {
            return ""
        }
        return table.rows[row][column]
    }

    var body: some View {
        let widths = columnWidths
        let heights = rowHeights(for: widths)
        let totalHeight = heights.reduce(0, +)

        return VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(0..<table.rowCount, id: \.self) { row in
                        GridRow {
                            ForEach(0..<columns, id: \.self) { column in
                                cell(row: row, column: column)
                                    .frame(
                                        width: widths.indices.contains(column) ? widths[column] : 120,
                                        height: heights.indices.contains(row) ? heights[row] : 0,
                                        alignment: .topLeading
                                    )
                                    .background(row == 0 ? Palette.hover : Color.clear)
                                    .overlay(alignment: .trailing) {
                                        if column < columns - 1 {
                                            Rectangle()
                                                .fill(Palette.border)
                                                .frame(width: 1)
                                        }
                                    }
                                    .overlay(alignment: .bottom) {
                                        if row < table.rowCount - 1 {
                                            Rectangle()
                                                .fill(Palette.border)
                                                .frame(height: 1)
                                        }
                                    }
                            }
                        }
                    }
                }
                .opaquePanel(cornerRadius: 6)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .frame(height: totalHeight, alignment: .topLeading)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: TableWidthPreferenceKey.self,
                        value: proxy.size.width
                    )
                }
            )
        }
        .onPreferenceChange(TableWidthPreferenceKey.self) { width in
            guard width > 0, abs(width - availableWidth) > 0.5 else { return }
            availableWidth = width
        }
    }

    private func cell(row: Int, column: Int) -> some View {
        MathTableCell(
            text: Binding(
                get: { viewModel.tableCell(blockID: block.id, row: row, column: column) },
                set: { viewModel.setTableCell(blockID: block.id, row: row, column: column, value: $0) }
            ),
            isHeader: row == 0
        )
    }
}

private struct MathTableCell: View {
    @Binding var text: String
    let isHeader: Bool
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var hasInlineFormatting: Bool {
        TableCellMetrics.hasInlineFormatting(text)
    }

    private var showsRenderedContent: Bool {
        !isFocused && hasInlineFormatting
    }

    private var minimumHeight: CGFloat? {
        if text.contains("$") { return 46 }
        if hasInlineFormatting { return 32 }
        return nil
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextField("", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(nil)
                .font(.system(size: 12.5, weight: isHeader ? .semibold : .regular))
                .foregroundStyle(showsRenderedContent ? Color.clear : Palette.primaryText)
                .focused($isFocused)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .fixedSize(horizontal: false, vertical: true)

            if hasInlineFormatting {
                MathCellRenderedText(
                    text: text,
                    isHeader: isHeader,
                    colorScheme: colorScheme
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .opacity(showsRenderedContent ? 1 : 0)
                .allowsHitTesting(false)
            }
        }
        .frame(minHeight: minimumHeight)
        .clipped()
    }
}

private struct MathCellRenderedText: NSViewRepresentable {
    let text: String
    let isHeader: Bool
    let colorScheme: ColorScheme

    private static let attributedCache = NSCache<NSString, NSAttributedString>()
    private static let heightCache = NSCache<NSString, NSNumber>()

    private var cacheKey: NSString {
        "\(text)|\(isHeader)|\(colorScheme == .dark ? "dark" : "light")" as NSString
    }

    func makeNSView(context: Context) -> NSTextView {
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        return textView
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        let attributed = makeAttributedString()
        // Setting the whole storage invalidates layout and display, so only do
        // it when the attributed string actually changed. Comparing the string
        // itself keeps theme/color-scheme updates (new cache key, new string)
        // applying while skipping the repeated no-op passes.
        if context.coordinator.lastAttributed?.isEqual(attributed) != true {
            textView.textStorage?.setAttributedString(attributed)
            context.coordinator.lastAttributed = attributed
        }
        textView.textColor = .luminotesPrimaryText
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: NSTextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }

        let heightKey = "\(cacheKey)|\(Int(width.rounded()))" as NSString
        if let cached = Self.heightCache.object(forKey: heightKey) {
            return CGSize(width: width, height: cached.doubleValue)
        }

        let textContainer = NSTextContainer(
            size: NSSize(width: width, height: .greatestFiniteMagnitude)
        )
        textContainer.lineFragmentPadding = 0

        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(textContainer)

        let storage = NSTextStorage(attributedString: makeAttributedString())
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: textContainer)

        let used = layoutManager.usedRect(for: textContainer)
        let height = ceil(used.height)
        Self.heightCache.setObject(NSNumber(value: Double(height)), forKey: heightKey)
        return CGSize(width: width, height: height)
    }

    private func makeAttributedString() -> NSAttributedString {
        if let cached = Self.attributedCache.object(forKey: cacheKey) {
            return cached
        }

        let font = NSFont.systemFont(
            ofSize: 12.5,
            weight: isHeader ? .semibold : .regular
        )
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 0
        let attributed = MarkdownParser.parseInline(text).attributedString(
            baseFont: font,
            color: .luminotesPrimaryText,
            paragraphStyle: paragraphStyle,
            allowsInlineStyles: true,
            mathDisplayStyle: true
        )
        Self.attributedCache.setObject(attributed, forKey: cacheKey)
        return attributed
    }

    final class Coordinator {
        var lastAttributed: NSAttributedString?
    }
}

private struct TableOptionsMenu: View {
    let viewModel: EditorViewModel
    let block: Block
    @AppStorage("Luminotes.tableLayoutMode") private var layoutMode: TableLayoutMode = .fillWidth

    private var table: TableData {
        block.table ?? TableData()
    }

    var body: some View {
        Menu {
            Toggle(
                "Fit content",
                isOn: Binding(
                    get: { layoutMode == .fitContent },
                    set: { selected in
                        if selected { layoutMode = .fitContent }
                    }
                )
            )

            Toggle(
                "Fill width",
                isOn: Binding(
                    get: { layoutMode == .fillWidth },
                    set: { selected in
                        if selected { layoutMode = .fillWidth }
                    }
                )
            )

            Divider()

            Button {
                viewModel.addTableRow(block.id)
            } label: {
                Label("Add row", systemImage: "plus")
            }

            Button {
                viewModel.addTableColumn(block.id)
            } label: {
                Label("Add column", systemImage: "plus")
            }

            Divider()

            Button(role: .destructive) {
                viewModel.removeTableRow(block.id)
            } label: {
                Label("Remove last row", systemImage: "minus")
            }
            .disabled(table.rowCount <= 1)

            Button(role: .destructive) {
                viewModel.removeTableColumn(block.id)
            } label: {
                Label("Remove last column", systemImage: "minus")
            }
            .disabled(table.columnCount <= 1)
        } label: {
            Image(systemName: "tablecells")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 18, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .pointingHandCursor()
        .menuIndicator(.hidden)
        .help("Table options")
    }
}

private struct SixDotHandle: View {
    var body: some View {
        VStack(spacing: 2.4) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 2.4) {
                    Circle()
                        .frame(width: 2.5, height: 2.5)
                    Circle()
                        .frame(width: 2.5, height: 2.5)
                }
            }
        }
        .foregroundStyle(Palette.secondaryText)
    }
}

private struct TableWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}


/// Tracks the window-space frame of every realized block row without
/// publishing SwiftUI state. This is used for shift-click and drag selection,
/// where the row under the pointer must be known even when it is not a text
/// block with an `NSTextView`.
@MainActor
final class BlockFrameRegistry {
    static let shared = BlockFrameRegistry()

    private struct WeakView {
        weak var view: NSView?
    }

    private var views: [UUID: WeakView] = [:]

    func register(_ blockID: UUID, view: NSView) {
        views[blockID] = WeakView(view: view)
    }

    func unregister(_ blockID: UUID, view: NSView) {
        if views[blockID]?.view === view {
            views.removeValue(forKey: blockID)
        }
    }

    func blockID(at point: NSPoint, in window: NSWindow, nearest: Bool) -> UUID? {
        blockHit(at: point, in: window, nearest: nearest)?.id
    }

    func blockHit(
        at point: NSPoint,
        in window: NSWindow,
        nearest: Bool
    ) -> (id: UUID, rect: CGRect)? {
        var hits: [(id: UUID, rect: CGRect)] = []

        for (id, reference) in views {
            guard let view = reference.view,
                  view.window === window,
                  !view.isHiddenOrHasHiddenAncestor else {
                continue
            }
            let rect = view.convert(view.bounds, to: nil)
            if rect.width > 0, rect.height > 0 {
                hits.append((id, rect))
            }
        }

        guard !hits.isEmpty else { return nil }
        if let exact = hits.first(where: { $0.rect.contains(point) }) {
            return (exact.id, exact.rect)
        }
        guard nearest else { return nil }

        return hits.min { lhs, rhs in
            distanceSquared(from: point, to: lhs.rect) <
                distanceSquared(from: point, to: rhs.rect)
        }
    }

    private func distanceSquared(from point: NSPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

struct BlockFrameReporter: NSViewRepresentable {
    let blockID: UUID

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.blockID = blockID
        BlockFrameRegistry.shared.register(blockID, view: view)
        return view
    }

    func updateNSView(_ view: ReporterView, context: Context) {
        guard view.blockID != blockID else { return }
        if let oldID = view.blockID {
            BlockFrameRegistry.shared.unregister(oldID, view: view)
        }
        view.blockID = blockID
        BlockFrameRegistry.shared.register(blockID, view: view)
    }

    static func dismantleNSView(_ view: ReporterView, coordinator: Coordinator) {
        if let blockID = view.blockID {
            BlockFrameRegistry.shared.unregister(blockID, view: view)
        }
    }

    final class Coordinator {}

    final class ReporterView: NSView {
        var blockID: UUID?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}
