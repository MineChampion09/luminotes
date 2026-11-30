import AppKit
import SwiftUI
import WebKit

struct MermaidBlockView: View {
    let viewModel: EditorViewModel
    let block: Block

    @State private var isEditing = false
    @State private var draft = ""
    @State private var diagramHeight: CGFloat = 150
    @State private var diagramImage: NSImage?
    @State private var displayWidth: CGFloat = 0
    @State private var didAutoEdit = false
    @Environment(\.colorScheme) private var colorScheme

    private var source: String {
        block.text.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var previewSource: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedSource: String {
        isEditing ? previewSource : source
    }

    private var theme: MermaidTheme {
        colorScheme == .dark ? .dark : .light
    }

    private var renderKey: MermaidRenderKey {
        MermaidRenderKey(
            source: displayedSource,
            theme: theme,
            width: displayWidth > 0 ? displayWidth : 640
        )
    }

    private var renderTaskID: MermaidRenderTaskID {
        MermaidRenderTaskID(key: renderKey, widthIsMeasured: displayWidth > 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Rectangle()
                .fill(Palette.border.opacity(0.8))
                .frame(height: 1)

            content
        }
        .opaquePanel(cornerRadius: 8, fill: Palette.code)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .popover(isPresented: $isEditing, arrowEdge: .bottom) {
            editorPopover
        }
        .onAppear {
            guard source.isEmpty, !didAutoEdit else { return }
            didAutoEdit = true
            beginEditing()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "flowchart")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.secondaryText)

            Text("Mermaid diagram")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.primaryText)

            Spacer()

            Button {
                beginEditing()
            } label: {
                Label("Edit", systemImage: "pencil")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
            .help("Edit Mermaid source")
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
    }

    @ViewBuilder
    private var content: some View {
        if displayedSource.isEmpty {
            Button {
                beginEditing()
            } label: {
                VStack(spacing: 8) {
                    Image(systemName: "flowchart")
                        .font(.system(size: 23, weight: .light))
                        .foregroundStyle(Palette.tertiaryText)

                    Text("Add a Mermaid diagram")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 120)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainPointer)
        } else {
            diagramContent
                .frame(height: diagramHeight)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            beginEditing()
                        }
                }
                .help("Click to edit Mermaid source")
                .task(id: renderTaskID) {
                    await renderDisplayedDiagram()
                }
        }
    }

    private var diagramContent: some View {
        Group {
            if let diagramImage {
                Image(nsImage: diagramImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else {
                // Keep the previous estimated height while the first snapshot
                // for this key is being produced.
                Color.clear
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .preference(
                        key: MermaidWidthPreferenceKey.self,
                        value: proxy.size.width
                    )
            }
        }
        .onPreferenceChange(MermaidWidthPreferenceKey.self) { width in
            guard width > 0, abs(displayWidth - width) > 0.5 else { return }
            displayWidth = width
        }
    }

    @MainActor
    private func renderDisplayedDiagram() async {
        // The width preference lands during the first layout pass. Wait for it
        // so the (expensive) initial render is done at the real width.
        guard displayWidth > 0 else { return }

        if isEditing {
            // The live preview follows `draft`; debounce it so typing does not
            // queue a Mermaid render for every keystroke.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
        }

        let key = renderKey
        guard !key.source.isEmpty else { return }

        if let cached = MermaidRenderService.shared.cachedRender(
            source: key.source,
            theme: key.theme,
            width: key.width
        ) {
            guard !Task.isCancelled else { return }
            apply(cached)
            return
        }

        guard let result = await MermaidRenderService.shared.render(
            source: key.source,
            theme: key.theme,
            width: key.width
        ) else {
            return
        }
        // The row may have scrolled away, or the source/theme/width may have
        // changed while the shared renderer was busy. Never apply stale output.
        guard !Task.isCancelled else { return }
        apply(result)
    }

    private func apply(_ result: (image: NSImage, height: CGFloat)) {
        diagramImage = result.image
        if abs(diagramHeight - result.height) > 0.5 {
            diagramHeight = result.height
        }
    }

    private var editorPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "flowchart")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Mermaid source")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(Palette.secondaryText)

            SourceTextEditor(text: $draft, fontSize: 12)
                .frame(width: 480, height: 260)
                .background(Palette.code)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Palette.border, lineWidth: 1)
                )

            HStack {
                Spacer()
                Button("Cancel") {
                    isEditing = false
                }
                .buttonStyle(.plainPointer)
                .foregroundStyle(Palette.secondaryText)

                Button("Done") {
                    viewModel.updateText(
                        block.id,
                        text: RichText(previewSource)
                    )
                    isEditing = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .font(.system(size: 11.5, weight: .medium))
        }
        .padding(14)
        .frame(width: 508)
        .onExitCommand {
            isEditing = false
        }
    }

    private func beginEditing() {
        draft = source
        isEditing = true
    }
}

private struct MermaidWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct MermaidRenderTaskID: Hashable {
    let key: MermaidRenderKey
    let widthIsMeasured: Bool
}

enum MermaidTheme: String {
    case light
    case dark
}

private enum MermaidPage {
    static let html: String? = {
        guard let url = Bundle.main.url(forResource: "pele.global", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }

        // Keep the embedded script from closing the surrounding HTML tag.
        let safeScript = script.replacingOccurrences(of: "</script", with: "<\\/script")

        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
            :root { color-scheme: light dark; }
            html, body {
                margin: 0;
                padding: 0;
                width: 100%;
                height: 100%;
                background: transparent;
                overflow: hidden;
            }
            #diagram {
                width: 100%;
                min-height: 24px;
                box-sizing: border-box;
                display: flex;
                align-items: flex-start;
                justify-content: center;
                --pele-font: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
                --pele-font-mono: ui-monospace, "SF Mono", Menlo, monospace;
                --pele-radius: 6px;
            }
            #diagram > svg {
                display: block;
                flex: 0 0 auto;
                max-width: 100%;
                margin: 0 auto;
            }
            #diagram .pele-error {
                font: 12px -apple-system, BlinkMacSystemFont, sans-serif;
                line-height: 1.45;
                white-space: pre-wrap;
                text-align: left;
                padding: 8px 10px;
                flex: 1 1 auto;
            }
        </style>
        </head>
        <body>
        <div id="diagram"></div>
        <script>\(safeScript)</script>
        <script>
        (function () {
            var container = document.getElementById('diagram');
            var mounted = null;
            var lastSource = null;
            var frameScheduled = false;

            var light = {
                '--pele-bg': 'transparent',
                '--pele-fg': '#37352f',
                '--pele-muted': '#787774',
                '--pele-line': '#4a4843',
                '--pele-surface': 'rgba(55, 53, 47, 0.045)',
                '--pele-surface-alt': 'rgba(55, 53, 47, 0.08)',
                '--pele-border': 'rgba(55, 53, 47, 0.16)',
                '--pele-accent': '#2f6fed',
                '--pele-error': '#c0392b'
            };

            var dark = {
                '--pele-bg': 'transparent',
                '--pele-fg': '#dadada',
                '--pele-muted': '#9a9a97',
                '--pele-line': '#c7c7c3',
                '--pele-surface': 'rgba(255, 255, 255, 0.06)',
                '--pele-surface-alt': 'rgba(255, 255, 255, 0.10)',
                '--pele-border': 'rgba(255, 255, 255, 0.16)',
                '--pele-accent': '#6c9cff',
                '--pele-error': '#ff8078'
            };

            function postHeight() {
                if (frameScheduled) return;
                frameScheduled = true;
                requestAnimationFrame(function () {
                    frameScheduled = false;
                    var rect = container.getBoundingClientRect();
                    var height = Math.ceil(rect.height + 4);
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pele) {
                        window.webkit.messageHandlers.pele.postMessage({
                            type: 'height',
                            height: height
                        });
                    }
                });
            }

            function applyTheme(theme) {
                var variables = theme === 'dark' ? dark : light;
                for (var key in variables) {
                    container.style.setProperty(key, variables[key]);
                }
                document.documentElement.style.colorScheme = theme;
            }

            window.luminotes = {
                render: function (source, theme) {
                    applyTheme(theme);

                    if (mounted) {
                        if (source !== lastSource) {
                            lastSource = source;
                            mounted.update(source);
                        }
                        postHeight();
                        return;
                    }

                    lastSource = source;
                    mounted = pele.mount(container, source, {
                        zoom: false,
                        links: false,
                        images: false,
                        padding: 0
                    });
                    postHeight();
                }
            };

            var observer = new ResizeObserver(postHeight);
            observer.observe(document.body);
            observer.observe(container);
            window.addEventListener('load', postHeight);
        })();
        </script>
        </body>
        </html>
        """
    }()

    static let missingLibraryHTML = """
    <!doctype html>
    <html>
    <head>
    <meta charset="utf-8">
    <style>
        html, body {
            margin: 0;
            height: 100%;
            background: transparent;
            overflow: hidden;
        }
        body {
            display: flex;
            align-items: center;
            justify-content: center;
            font: 12px -apple-system, BlinkMacSystemFont, sans-serif;
            color: #787774;
        }
    </style>
    </head>
    <body>Could not load the bundled diagram renderer.</body>
    </html>
    """
}

// MARK: - Shared renderer

struct MermaidRenderKey: Hashable {
    let source: String
    let theme: MermaidTheme
    let widthBucket: Int

    init(source: String, theme: MermaidTheme, width: CGFloat) {
        self.source = source
        self.theme = theme
        self.widthBucket = MermaidRenderService.widthBucket(for: width)
    }

    var width: CGFloat { CGFloat(widthBucket) }
}

struct MermaidRenderResult {
    let image: NSImage
    let height: CGFloat
}

/// Renders Mermaid diagrams in one long-lived offscreen `WKWebView`.
///
/// A `WKWebView` per diagram made scrolling pay for a WebKit process launch,
/// the system font registry walk, and a 700 KB script parse every time a
/// diagram scrolled into view. This service creates one web view lazily, loads
/// `MermaidPage.html` once, and keeps its web process warm for the lifetime of
/// the app. Each diagram is reduced to a cached snapshot image, so the scroll
/// path contains no web views at all.
@MainActor
final class MermaidRenderService: NSObject {
    static let shared = MermaidRenderService()

    /// Snapshots are a few megabytes each; keep the cache deliberately small
    /// and drop the oldest entries when it is full.
    private static let cacheLimit = 60
    private static let heightWaitTimeout: TimeInterval = 0.4
    private static let heightSettleDelay: TimeInterval = 0.09
    private static let loadTimeout: TimeInterval = 8

    private var cache: [MermaidRenderKey: MermaidRenderResult] = [:]
    private var cacheOrder: [MermaidRenderKey] = []
    private var inFlight: [MermaidRenderKey: Task<MermaidRenderResult?, Never>] = [:]

    private var webView: WKWebView?
    private var hostWindow: NSWindow?
    private var isPageReady = false
    private var didFailLoading = false
    private var loadWaiters: [CheckedContinuation<Bool, Never>] = []
    private var loadTimeoutTask: Task<Void, Never>?

    /// The one shared web page renders one diagram at a time, so renders queue
    /// here. `isRendering` owns the slot; the waiters take over ownership in
    /// order when it is released.
    private var isRendering = false
    private var renderWaiters: [CheckedContinuation<Void, Never>] = []

    private var heightWaiter: CheckedContinuation<CGFloat?, Never>?
    private var heightSequence: UInt64 = 0
    private var pendingHeight: CGFloat?
    private var heightSettleTask: Task<Void, Never>?

    nonisolated static func widthBucket(for width: CGFloat) -> Int {
        let clamped = min(max(width, 240), 2400)
        return max(240, Int(clamped / 16) * 16)
    }

    func cachedRender(
        source: String,
        theme: MermaidTheme,
        width: CGFloat
    ) -> (image: NSImage, height: CGFloat)? {
        let key = MermaidRenderKey(source: source, theme: theme, width: width)
        guard let result = cache[key] else { return nil }
        return (result.image, result.height)
    }

    /// Renders `source` at `width` and returns a transparent snapshot plus the
    /// diagram height. Calls for the same key are coalesced, so a diagram that
    /// scrolls back into view while its first render is still running waits on
    /// that render instead of starting another one.
    func render(
        source: String,
        theme: MermaidTheme,
        width: CGFloat
    ) async -> (image: NSImage, height: CGFloat)? {
        let key = MermaidRenderKey(source: source, theme: theme, width: width)
        if let result = cache[key] {
            return (result.image, result.height)
        }

        let task: Task<MermaidRenderResult?, Never>
        if let existing = inFlight[key] {
            task = existing
        } else {
            task = Task { @MainActor [weak self] in
                guard let self else { return nil }
                defer { self.inFlight[key] = nil }
                return await self.performRender(key: key)
            }
            inFlight[key] = task
        }

        guard let result = await task.value else { return nil }
        return (result.image, result.height)
    }

    private func performRender(key: MermaidRenderKey) async -> MermaidRenderResult? {
        if let cached = cache[key] { return cached }

        await acquireRenderSlot()
        defer { releaseRenderSlot() }

        // Another (coalesced) render may have produced this key while we waited.
        if let cached = cache[key] { return cached }
        guard let webView = await readyWebView() else { return nil }

        let width = key.width
        resizeHost(to: CGSize(width: width, height: max(200, webView.frame.height)))
        webView.layoutSubtreeIfNeeded()

        let source = Self.jsonString(key.source)
        let theme = Self.jsonString(key.theme.rawValue)
        let script = "window.luminotes.render(\(source), \(theme));"

        // The height postMessage is the primary signal; measuring afterwards is
        // both a cross-check and a fallback for when WebKit throttles rAF in the
        // offscreen host window.
        let postedHeight = await renderAndWaitForHeight(webView, script: script)
        let measuredHeight = await measureHeight(webView)
        let height = min(max(measuredHeight ?? postedHeight ?? 150, 48), 8000)

        resizeHost(to: CGSize(width: width, height: height))
        webView.layoutSubtreeIfNeeded()

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let image = await snapshot(of: rect, in: webView) else { return nil }

        let result = MermaidRenderResult(image: image, height: height)
        store(result, for: key)
        return result
    }

    // MARK: Web view

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }

        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.userContentController.add(self, name: "pele")

        let view = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 400),
            configuration: configuration
        )
        view.allowsMagnification = false
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        view.navigationDelegate = self

        // `takeSnapshot` is reliable only for a web view that has a window and
        // a live rendering surface. Host it in a transparent, mouse-ignoring,
        // non-activating window parked far off screen: never part of the app's
        // visible hierarchy, but still a real window. Alpha zero also keeps it
        // out of window-server compositing; WebKit's snapshot renders page
        // content itself, so transparency does not affect the captured image.
        let container = NSView(frame: view.frame)
        container.autoresizesSubviews = false
        container.addSubview(view)

        let window = NSWindow(
            contentRect: view.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = container
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.isMovable = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.ignoresCycle, .fullScreenAuxiliary]
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderBack(nil)

        self.webView = view
        self.hostWindow = window

        let html = MermaidPage.html ?? MermaidPage.missingLibraryHTML
        view.loadHTMLString(html, baseURL: nil)

        return view
    }

    private func resizeHost(to size: CGSize) {
        hostWindow?.setContentSize(NSSize(width: size.width, height: size.height))
        webView?.frame = CGRect(origin: .zero, size: size)
    }

    private func readyWebView() async -> WKWebView? {
        if isPageReady, let webView { return webView }
        guard !didFailLoading, MermaidPage.html != nil else { return nil }

        let view = ensureWebView()
        if isPageReady { return view }

        let loaded = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            loadWaiters.append(continuation)
            guard loadWaiters.count == 1 else { return }

            loadTimeoutTask?.cancel()
            loadTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.loadTimeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.finishLoading(success: false)
            }
        }
        return loaded ? view : nil
    }

    private func finishLoading(success: Bool) {
        loadTimeoutTask?.cancel()
        loadTimeoutTask = nil
        isPageReady = success
        didFailLoading = !success

        let waiters = loadWaiters
        loadWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: success)
        }
    }

    // MARK: Rendering

    private func acquireRenderSlot() async {
        if !isRendering {
            isRendering = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            renderWaiters.append(continuation)
        }
    }

    private func releaseRenderSlot() {
        if renderWaiters.isEmpty {
            isRendering = false
        } else {
            // Hand the slot straight to the next waiter.
            renderWaiters.removeFirst().resume()
        }
    }

    /// Arms the height waiter before evaluating the render script, then waits
    /// for the page to post its height through the existing `pele` handler.
    private func renderAndWaitForHeight(_ webView: WKWebView, script: String) async -> CGFloat? {
        heightSequence &+= 1
        let sequence = heightSequence

        return await withCheckedContinuation { (continuation: CheckedContinuation<CGFloat?, Never>) in
            pendingHeight = nil
            heightWaiter = continuation

            // Hard timeout; the caller falls back to measuring the DOM.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.heightWaitTimeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.resolveHeight(sequence: sequence)
            }

            webView.evaluateJavaScript(script) { [weak self] _, _ in
                // The render script has run, so the DOM is already laid out.
                // Give an in-flight height post a moment to arrive, then fall
                // back to measuring instead of waiting out the whole timeout.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    guard !Task.isCancelled else { return }
                    self?.resolveHeight(sequence: sequence)
                }
            }
        }
    }

    private func measureHeight(_ webView: WKWebView) async -> CGFloat? {
        let script = """
        (function () {
            var element = document.getElementById('diagram');
            if (!element) { return 0; }
            return Math.ceil(element.getBoundingClientRect().height + 4);
        })();
        """
        guard let raw = try? await webView.evaluateJavaScript(script),
              let value = raw as? NSNumber else {
            return nil
        }
        let height = CGFloat(value.doubleValue)
        return height > 0 ? min(max(height, 48), 8000) : nil
    }

    private func snapshot(of rect: CGRect, in webView: WKWebView) async -> NSImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
            let configuration = WKSnapshotConfiguration()
            configuration.rect = rect
            webView.takeSnapshot(with: configuration) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    // MARK: Height messages

    private func receiveHeight(_ height: CGFloat) {
        guard heightWaiter != nil else { return }

        // ResizeObserver and rAF can both report during a render. Wait for the
        // stream to settle briefly, then resolve with the latest value.
        let sequence = heightSequence
        pendingHeight = height
        heightSettleTask?.cancel()
        heightSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.heightSettleDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.resolveHeight(sequence: sequence)
        }
    }

    private func resolveHeight(sequence: UInt64? = nil) {
        if let sequence, sequence != heightSequence { return }
        guard let waiter = heightWaiter else { return }
        heightWaiter = nil
        heightSettleTask?.cancel()
        heightSettleTask = nil

        let value = pendingHeight
        pendingHeight = nil
        waiter.resume(returning: value)
    }

    // MARK: Cache

    private func store(_ result: MermaidRenderResult, for key: MermaidRenderKey) {
        if cache[key] == nil {
            cacheOrder.append(key)
        }
        cache[key] = result

        while cacheOrder.count > Self.cacheLimit {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    // MARK: Helpers

    private static func jsonString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return string
    }
}

extension MermaidRenderService: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(success: true)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finishLoading(success: false)
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        finishLoading(success: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit can kill the shared web process under memory pressure. Reload
        // the page so later renders have the warm HTML and mermaid runtime.
        isPageReady = false
        didFailLoading = false
        let html = MermaidPage.html ?? MermaidPage.missingLibraryHTML
        webView.loadHTMLString(html, baseURL: nil)
    }
}

extension MermaidRenderService: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "pele",
              let body = message.body as? [String: Any],
              body["type"] as? String == "height",
              let value = (body["height"] as? NSNumber)?.doubleValue else {
            return
        }

        receiveHeight(max(48, min(8000, CGFloat(value))))
    }
}
