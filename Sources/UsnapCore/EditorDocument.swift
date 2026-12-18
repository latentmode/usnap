import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public final class EditorDocument: ObservableObject {
    @Published public private(set) var baseImage: CGImage
    @Published public private(set) var logicalSize: CGSize
    @Published public private(set) var pixelScale: CGFloat
    @Published public var annotations: [Annotation] = []
    @Published public var selectedAnnotationID: UUID? = nil

    @Published public var activeTool: ToolType = .arrow {
        didSet {
            if activeTool == .crop && pendingCropRect == nil {
                pendingCropRect = CGRect(origin: .zero, size: logicalSize)
            } else if activeTool != .crop {
                pendingCropRect = nil
            }
        }
    }

    @Published public var activeColor: ColorRGBA
    @Published public var activeSize: CGFloat
    @Published public var blurStyle: BlurStyle

    @Published public var fileName: String
    @Published public var exportFormat: ExportFormat
    @Published public var zoomScale: CGFloat = 1.0
    @Published public var isAutoFit: Bool = true
    @Published public var pendingCropRect: CGRect? = nil
    @Published public var toastMessage: String? = nil
    @Published public private(set) var lastSavedURL: URL? = nil

    @Published public private(set) var canUndo: Bool = false
    @Published public private(set) var canRedo: Bool = false

    /// Incremented whenever the canvas needs a redraw (including in-place updates)
    @Published public private(set) var renderRevision: Int = 0

    private var undoStack: [EditorSnapshot] = []
    private var redoStack: [EditorSnapshot] = []
    private let maxUndoDepth = 60
    private let maxDistinctUndoImages = 4
    private var toastClearWorkItem: DispatchWorkItem?

    public init(
        cgImage: CGImage,
        logicalSize: CGSize? = nil,
        pixelScale: CGFloat? = nil,
        fileName: String? = nil,
        sourceURL: URL? = nil
    ) {
        self.baseImage = cgImage

        let resolvedScale: CGFloat
        let resolvedSize: CGSize
        if let pixelScale, let logicalSize {
            resolvedScale = max(0.5, pixelScale)
            resolvedSize = logicalSize
        } else if let pixelScale {
            resolvedScale = max(0.5, pixelScale)
            resolvedSize = CGSize(
                width: CGFloat(cgImage.width) / resolvedScale,
                height: CGFloat(cgImage.height) / resolvedScale
            )
        } else if let logicalSize, logicalSize.width > 0 {
            resolvedSize = logicalSize
            resolvedScale = max(1.0, CGFloat(cgImage.width) / logicalSize.width)
        } else {
            resolvedScale = 1.0
            resolvedSize = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        }

        self.pixelScale = resolvedScale
        self.logicalSize = resolvedSize

        let settings = AppSettings.shared
        self.activeColor = settings.defaultColor
        self.activeSize = settings.defaultSize
        self.blurStyle = settings.blurStyle
        self.exportFormat = settings.defaultFormat

        if let fileName {
            self.fileName = fileName
        } else if let sourceURL {
            self.fileName = sourceURL.deletingPathExtension().lastPathComponent
        } else {
            self.fileName = AppSettings.defaultFileName()
        }
        self.lastSavedURL = sourceURL
    }

    public static func fromImageURL(_ url: URL) -> EditorDocument? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        var scale: CGFloat = 1.0
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let dpi = props[kCGImagePropertyDPIWidth] as? Double,
           dpi > 100 {
            scale = CGFloat(dpi / 72.0)
        }
        let logical = CGSize(
            width: CGFloat(cgImage.width) / scale,
            height: CGFloat(cgImage.height) / scale
        )
        return EditorDocument(
            cgImage: cgImage,
            logicalSize: logical,
            pixelScale: scale,
            fileName: url.deletingPathExtension().lastPathComponent,
            sourceURL: url
        )
    }

    public static func fromNSImage(_ nsImage: NSImage, fileName: String? = nil) -> EditorDocument? {
        guard let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let logical: CGSize
        let scale: CGFloat
        if nsImage.size.width > 0 && nsImage.size.height > 0 {
            let inferredScale = CGFloat(cgImage.width) / nsImage.size.width
            if inferredScale >= 1.5 && inferredScale <= 3.5 {
                scale = round(inferredScale)
                logical = CGSize(
                    width: CGFloat(cgImage.width) / scale,
                    height: CGFloat(cgImage.height) / scale
                )
            } else {
                scale = 1.0
                logical = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
            }
        } else {
            scale = 1.0
            logical = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        }

        return EditorDocument(
            cgImage: cgImage,
            logicalSize: logical,
            pixelScale: scale,
            fileName: fileName
        )
    }

    // MARK: - Snapshot & Undo/Redo

    public var currentSnapshot: EditorSnapshot {
        EditorSnapshot(
            baseImage: baseImage,
            logicalSize: logicalSize,
            pixelScale: pixelScale,
            annotations: annotations
        )
    }

    public func pushUndoSnapshot(_ snapshot: EditorSnapshot? = nil) {
        let snap = snapshot ?? currentSnapshot
        undoStack.append(snap)
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst()
        }
        redoStack.removeAll(keepingCapacity: false)
        pruneExcessImageSnapshots()
        syncUndoFlags()
    }

    /// Prevents cropping/resizing large 4K/5K images from pinning unbounded old CGImages in RAM.
    private func pruneExcessImageSnapshots() {
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(baseImage)]
        var distinctCount = 1
        var cutoffIndex = 0
        for idx in stride(from: undoStack.count - 1, through: 0, by: -1) {
            let id = ObjectIdentifier(undoStack[idx].baseImage)
            if !seen.contains(id) {
                distinctCount += 1
                if distinctCount > maxDistinctUndoImages {
                    cutoffIndex = idx + 1
                    break
                }
                seen.insert(id)
            }
        }
        if cutoffIndex > 0 {
            undoStack.removeFirst(cutoffIndex)
        }
    }

    /// Immediately frees all retained undo/redo CGImage snapshots on window close.
    public func releaseHistory() {
        undoStack.removeAll(keepingCapacity: false)
        redoStack.removeAll(keepingCapacity: false)
        toastClearWorkItem?.cancel()
        toastClearWorkItem = nil
        syncUndoFlags()
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot)
        restore(previous)
        syncUndoFlags()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot)
        restore(next)
        syncUndoFlags()
    }

    private func restore(_ snapshot: EditorSnapshot) {
        self.baseImage = snapshot.baseImage
        self.logicalSize = snapshot.logicalSize
        self.pixelScale = snapshot.pixelScale
        self.annotations = snapshot.annotations
        if let sel = selectedAnnotationID, !annotations.contains(where: { $0.id == sel }) {
            selectedAnnotationID = nil
        }
        if activeTool == .crop {
            pendingCropRect = CGRect(origin: .zero, size: logicalSize)
        }
        bumpRevision()
    }

    private func syncUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    public func bumpRevision() {
        renderRevision &+= 1
    }

    // MARK: - Annotation Mutations

    public func addAnnotation(_ annotation: Annotation, select: Bool = true) {
        pushUndoSnapshot()
        annotations.append(annotation)
        if select {
            selectedAnnotationID = annotation.id
        }
        bumpRevision()
    }

    public func updateAnnotation(_ annotation: Annotation, recordUndo: Bool = false) {
        guard let idx = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        if recordUndo {
            pushUndoSnapshot()
        }
        annotations[idx] = annotation
        bumpRevision()
    }

    public func removeAnnotation(id: UUID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        annotations.removeAll(where: { $0.id == id })
        if selectedAnnotationID == id {
            selectedAnnotationID = nil
        }
        bumpRevision()
    }

    public func deleteSelectedAnnotation() {
        guard let id = selectedAnnotationID else { return }
        removeAnnotation(id: id)
    }

    public func clearAllAnnotations() {
        guard !annotations.isEmpty else { return }
        pushUndoSnapshot()
        annotations.removeAll()
        selectedAnnotationID = nil
        bumpRevision()
    }

    public func selectAnnotation(id: UUID?) {
        selectedAnnotationID = id
        if let id, let ann = annotations.first(where: { $0.id == id }) {
            activeColor = ann.color
            activeSize = ann.size
            if case .blur(_, let style) = ann.kind {
                blurStyle = style
            }
        }
        bumpRevision()
    }

    public func setColor(_ color: ColorRGBA) {
        activeColor = color
        AppSettings.shared.defaultColor = color
        if let id = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == id }) {
            if annotations[idx].color != color {
                pushUndoSnapshot()
                annotations[idx].color = color
                bumpRevision()
            }
        }
    }

    public func setSize(_ size: CGFloat, recordUndo: Bool = false, persistPreference: Bool = false) {
        let clamped = max(1.0, min(10.0, size))
        activeSize = clamped
        if persistPreference {
            AppSettings.shared.defaultSize = clamped
        }
        if let id = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == id }) {
            if abs(annotations[idx].size - clamped) > 0.01 {
                if recordUndo {
                    pushUndoSnapshot()
                }
                annotations[idx].size = clamped
                bumpRevision()
            }
        }
    }

    public func setBlurStyle(_ style: BlurStyle) {
        blurStyle = style
        AppSettings.shared.blurStyle = style
        if let id = selectedAnnotationID,
           let idx = annotations.firstIndex(where: { $0.id == id }),
           case .blur(let rect, let existingStyle) = annotations[idx].kind,
           existingStyle != style {
            pushUndoSnapshot()
            annotations[idx].kind = .blur(rect: rect, style: style)
            bumpRevision()
        }
    }

    // MARK: - Crop & Resize

    public func applyCrop(_ cropRectLogical: CGRect) {
        let bounds = CGRect(origin: .zero, size: logicalSize)
        let clamped = cropRectLogical.standardized.intersection(bounds)
        guard clamped.width >= 8, clamped.height >= 8 else { return }

        // CGImage.cropping uses top-left origin in pixel coordinates
        let pxRect = CGRect(
            x: round(clamped.minX * pixelScale),
            y: round(clamped.minY * pixelScale),
            width: max(1, round(clamped.width * pixelScale)),
            height: max(1, round(clamped.height * pixelScale))
        )
        guard let croppedCG = baseImage.cropping(to: pxRect) else { return }

        pushUndoSnapshot()
        baseImage = croppedCG
        logicalSize = CGSize(
            width: CGFloat(croppedCG.width) / pixelScale,
            height: CGFloat(croppedCG.height) / pixelScale
        )
        let dx = -clamped.minX
        let dy = -clamped.minY
        annotations = annotations.map { $0.translated(dx: dx, dy: dy) }
        pendingCropRect = nil
        activeTool = .arrow
        isAutoFit = true
        bumpRevision()
        showToast("Cropped to \(Int(round(logicalSize.width)))×\(Int(round(logicalSize.height)))")
    }

    public func cancelCrop() {
        pendingCropRect = nil
        activeTool = .arrow
        bumpRevision()
    }

    public func applyResize(newPixelWidth: Int, newPixelHeight: Int) {
        let w = max(16, min(12000, newPixelWidth))
        let h = max(16, min(12000, newPixelHeight))
        guard w != baseImage.width || h != baseImage.height else { return }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        ctx.interpolationQuality = .high
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let resizedCG = ctx.makeImage() else { return }

        let newLogical = CGSize(
            width: CGFloat(w) / pixelScale,
            height: CGFloat(h) / pixelScale
        )
        let sx = newLogical.width / max(1, logicalSize.width)
        let sy = newLogical.height / max(1, logicalSize.height)

        pushUndoSnapshot()
        baseImage = resizedCG
        logicalSize = newLogical
        annotations = annotations.map { $0.scaled(sx: sx, sy: sy) }
        bumpRevision()
        showToast("Resized to \(w)×\(h) px")
    }

    // MARK: - Clipboard, Saving, & Drag Export

    @discardableResult
    public func copyToClipboard() -> Bool {
        let snapshot = currentSnapshot
        // Render full Retina CGImage ONCE (avoids double-rendering & giant uncompressed TIFF allocation!)
        guard let cgImage = AnnotationRenderer.shared.renderCGImage(snapshot: snapshot),
              let pngData = AnnotationRenderer.shared.encodeCGImage(cgImage, pixelScale: snapshot.pixelScale, format: .png) else {
            return false
        }

        let pb = NSPasteboard.general
        pb.clearContents()

        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        let ok = pb.writeObjects([item])
        if ok {
            showToast("Copied to Clipboard")
        }
        return ok
    }

    public var sanitizedFullFileName: String {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? AppSettings.defaultFileName() : trimmed
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(base).\(exportFormat.fileExtension)"
    }

    @discardableResult
    public func saveToDefaultDirectory() -> URL? {
        let dir = AppSettings.shared.saveDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = uniqueFileURL(in: dir, baseName: fileName, ext: exportFormat.fileExtension)
        if save(to: url) {
            return url
        }
        return nil
    }

    @discardableResult
    public func save(to url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let fmt: ExportFormat = (ext == "jpg" || ext == "jpeg") ? .jpg : .png
        guard let data = AnnotationRenderer.shared.encodeData(snapshot: currentSnapshot, format: fmt) else {
            return false
        }
        do {
            try data.write(to: url, options: .atomic)
            lastSavedURL = url
            if AppSettings.shared.copyOnSave {
                _ = copyToClipboard()
            }
            showToast("Saved \(url.lastPathComponent)")
            return true
        } catch {
            showToast("Save failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Writes a temporary rendered file suitable for dragging straight into Slack / Finder / browsers.
    public func writeTempFileForDrag() -> URL? {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("usnapDrag", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        Self.pruneDragTempDirectory(tempDir, keepLatest: 4)
        let target = tempDir.appendingPathComponent(sanitizedFullFileName)
        guard let data = AnnotationRenderer.shared.encodeData(snapshot: currentSnapshot, format: exportFormat) else {
            return nil
        }
        do {
            try data.write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }

    public static func cleanupDragTempFiles() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("usnapDrag", isDirectory: true)
        try? FileManager.default.removeItem(at: tempDir)
    }

    private static func pruneDragTempDirectory(_ dir: URL, keepLatest: Int) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ), urls.count > keepLatest else { return }

        let sorted = urls.sorted {
            let d1 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d2 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d1 > d2
        }
        for stale in sorted.dropFirst(keepLatest) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    public func showToast(_ message: String) {
        toastClearWorkItem?.cancel()
        toastMessage = message
        let work = DispatchWorkItem { [weak self] in
            self?.toastMessage = nil
        }
        toastClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func uniqueFileURL(in directory: URL, baseName: String, ext: String) -> URL {
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = (trimmed.isEmpty ? AppSettings.defaultFileName() : trimmed)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")

        var candidate = directory.appendingPathComponent("\(safeBase).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(safeBase) \(counter).\(ext)")
            counter += 1
        }
        return candidate
    }
}
