import SwiftUI

struct InlineMathEditorView: View {
    let onSave: (String) -> Void
    let onChange: (String) -> Void
    let onCancel: () -> Void

    @State private var latex: String
    @State private var previewTask: Task<Void, Never>?
    @State private var isFinishing = false
    @FocusState private var fieldFocused: Bool

    init(
        initialLatex: String,
        onSave: @escaping (String) -> Void,
        onChange: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _latex = State(initialValue: initialLatex)
        self.onSave = onSave
        self.onChange = onChange
        self.onCancel = onCancel
    }

    private var trimmedLatex: String {
        latex.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "function")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Inline equation")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(Palette.secondaryText)

            TextField("E = mc^2", text: $latex)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Palette.primaryText)
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(Palette.hover)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .focused($fieldFocused)
                .onSubmit {
                    commit()
                }

            HStack {
                Spacer()

                Button("Cancel") {
                    finish(onCancel)
                }
                .buttonStyle(.plainPointer)
                .foregroundStyle(Palette.secondaryText)

                Button("Done") {
                    commit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .font(.system(size: 11.5, weight: .medium))
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            fieldFocused = true
        }
        .onChange(of: latex) { _, _ in
            schedulePreviewUpdate()
        }
        .onDisappear {
            // The popover can be dismissed without Save or Cancel; make sure the
            // last typed value is applied so the visible math is up to date.
            guard !isFinishing else { return }
            previewTask?.cancel()
            previewTask = nil
            onChange(trimmedLatex)
        }
        .onExitCommand {
            finish(onCancel)
        }
    }

    /// Rasterizing the equation is expensive, so the live preview only updates
    /// once the user pauses typing.
    private func schedulePreviewUpdate() {
        let latex = trimmedLatex
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            onChange(latex)
        }
    }

    private func commit() {
        finish { onSave(trimmedLatex) }
    }

    private func finish(_ action: () -> Void) {
        isFinishing = true
        previewTask?.cancel()
        previewTask = nil
        action()
    }
}
