import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UsnapCore

final class EditorWindowController: NSWindowController, NSWindowDelegate {
    let editorDocument: EditorDocument
    weak var canvasView: AnnotationCanvasView?
    var onClose: ((EditorWindowController) -> Void)?
    var onRequestNewCapture: (() -> Void)?
    var onRequestOpenFile: (() -> Void)?
    var onOpenDroppedImage: ((URL) -> Void)?
    var onRequestPreferences: (() -> Void)?

    init(
        document: EditorDocument,
        onRequestNewCapture: @escaping () -> Void,
        onRequestOpenFile: @escaping () -> Void,
        onOpenDroppedImage: @escaping (URL) -> Void,
        onRequestPreferences: @escaping () -> Void
    ) {
        self.editorDocument = document
        self.onRequestNewCapture = onRequestNewCapture
        self.onRequestOpenFile = onRequestOpenFile
        self.onOpenDroppedImage = onOpenDroppedImage
        self.onRequestPreferences = onRequestPreferences

        let initialRect = Self.preferredWindowRect(for: document.logicalSize)
        let window = EditorWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.backgroundColor = NSColor(srgbRed: 0.088, green: 0.092, blue: 0.108, alpha: 1.0)
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 780, height: 460)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        super.init(window: window)
        window.delegate = self
        window.editorController = self

        let rootView = EditorView(
            document: document,
            onNewCapture: { [weak self] in self?.onRequestNewCapture?() },
            onSaveAs: { [weak self] in self?.performSaveAs() },
            onOpenFile: { [weak self] in self?.onRequestOpenFile?() },
            onOpenDroppedImage: { [weak self] url in self?.onOpenDroppedImage?(url) },
            onOpenPreferences: { [weak self] in self?.onRequestPreferences?() },
            onCanvasReady: { [weak self] canvas in
                self?.canvasView = canvas
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.safeAreaRegions = []
        window.contentView = hosting
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private static func preferredWindowRect(for logicalSize: CGSize) -> NSRect {
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxW = screenFrame.width * 0.86
        let maxH = screenFrame.height * 0.86
        let chromeW: CGFloat = 48
        let chromeH: CGFloat = 128

        let desiredW = min(maxW, max(780, logicalSize.width + chromeW))
        let desiredH = min(maxH, max(480, logicalSize.height + chromeH))
        return NSRect(x: 0, y: 0, width: desiredW, height: desiredH)
    }

    func focusCanvas() {
        if let canvas = canvasView {
            window?.makeFirstResponder(canvas)
        }
    }

    func performCopyImage() {
        canvasView?.commitInlineTextEditing()
        _ = editorDocument.copyToClipboard()
    }

    func performQuickSave() {
        canvasView?.commitInlineTextEditing()
        _ = editorDocument.saveToDefaultDirectory()
    }

    func performSaveAs() {
        canvasView?.commitInlineTextEditing()
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.directoryURL = AppSettings.shared.saveDirectoryURL
        panel.nameFieldStringValue = editorDocument.sanitizedFullFileName
        panel.allowedContentTypes = editorDocument.exportFormat == .png ? [.png, .jpeg] : [.jpeg, .png]

        guard let win = window else { return }
        panel.beginSheetModal(for: win) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            _ = self?.editorDocument.save(to: url)
        }
    }

    func performUndo() {
        canvasView?.commitInlineTextEditing()
        editorDocument.undo()
    }

    func performRedo() {
        canvasView?.commitInlineTextEditing()
        editorDocument.redo()
    }

    func performZoomIn() {
        editorDocument.isAutoFit = false
        editorDocument.zoomScale = min(5.0, editorDocument.zoomScale * 1.2)
    }

    func performZoomOut() {
        editorDocument.isAutoFit = false
        editorDocument.zoomScale = max(0.2, editorDocument.zoomScale / 1.2)
    }

    func performZoomFit() {
        editorDocument.isAutoFit = true
    }

    func performZoomActual() {
        editorDocument.isAutoFit = false
        editorDocument.zoomScale = 1.0
    }

    // MARK: - NSWindowDelegate (Clean memory release!)

    func windowWillClose(_ notification: Notification) {
        canvasView?.commitInlineTextEditing()
        editorDocument.releaseHistory()
        window?.contentView = nil
        onClose?(self)
    }
}

/// Custom NSWindow subclass that routes Cmd+C / Cmd+S / Cmd+Z cleanly to the editor
/// whenever the user is NOT actively editing text inside an NSTextView.
final class EditorWindow: NSWindow {
    weak var editorController: EditorWindowController?

    private var isEditingTextControl: Bool {
        firstResponder is NSTextView
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }

        // Cmd+C -> copy full annotated screenshot unless actively editing text!
        if flags == .command && chars == "c" {
            if isEditingTextControl {
                return super.performKeyEquivalent(with: event)
            }
            editorController?.performCopyImage()
            return true
        }

        // Cmd+S -> quick save
        if flags == .command && chars == "s" {
            editorController?.performQuickSave()
            return true
        }

        // Shift+Cmd+S -> Save As…
        if flags == [.command, .shift] && chars == "s" {
            editorController?.performSaveAs()
            return true
        }

        // Cmd+Z / Shift+Cmd+Z -> Undo / Redo (when not editing text)
        if flags == .command && chars == "z" && !isEditingTextControl {
            editorController?.performUndo()
            return true
        }
        if flags == [.command, .shift] && chars == "z" && !isEditingTextControl {
            editorController?.performRedo()
            return true
        }

        // Zoom shortcuts
        if flags == .command && chars == "0" {
            editorController?.performZoomFit()
            return true
        }
        if flags == .command && chars == "1" {
            editorController?.performZoomActual()
            return true
        }
        if flags == .command && (chars == "+" || chars == "=") {
            editorController?.performZoomIn()
            return true
        }
        if flags == .command && chars == "-" {
            editorController?.performZoomOut()
            return true
        }

        return super.performKeyEquivalent(with: event)
    }
}
