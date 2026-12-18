import AppKit
import Combine
import SwiftUI
import UsnapCore

final class AnnotationCanvasView: NSView, NSTextViewDelegate {
    let document: EditorDocument
    var onOpenDroppedImage: ((URL) -> Void)?

    private var cancellables: Set<AnyCancellable> = []

    // Active drag/draw state (kept out of SwiftUI @Published for 120fps zero-overhead dragging)
    private enum InteractionMode {
        case none
        case drawingNew(Annotation)
        case movingAnnotation(id: UUID, original: Annotation, startImgPt: CGPoint, didMove: Bool)
        case draggingHandle(id: UUID, handle: ControlHandle, original: Annotation, didMove: Bool)
        case movingCrop(original: CGRect, startImgPt: CGPoint)
        case resizingCrop(edge: CropHandle, original: CGRect, startImgPt: CGPoint)
    }

    private enum CropHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private var interaction: InteractionMode = .none
    private var editingAnnotationID: UUID? = nil
    private var inlineTextView: InlineAnnotationTextView? = nil
    private var inlineTextContainer: NSView? = nil

    // GPU-composited static layers (radial studio backdrop + shadow card + base screenshot texture)
    // so 120Hz annotation dragging NEVER re-blits the 4K/5K base screenshot or recomputes gradients/shadows!
    private let backdropGradientLayer = CAGradientLayer()
    private let cardShadowLayer = CALayer()
    private let cardClipLayer = CALayer()
    private let checkerboardLayer = CALayer()
    private let baseImageLayer = CALayer()
    private let annotationOverlayView = AnnotationVectorOverlayView()
    private var lastLoadedImageID: ObjectIdentifier? = nil
    private var didSetupGPULayers = false

    private static let checkerboardColor: NSColor = {
        let tileSize: CGFloat = 16
        let img = NSImage(size: NSSize(width: tileSize, height: tileSize))
        img.lockFocus()
        NSColor(srgbRed: 0.16, green: 0.165, blue: 0.18, alpha: 1.0).setFill()
        NSRect(x: 0, y: 0, width: tileSize, height: tileSize).fill()
        NSColor(srgbRed: 0.21, green: 0.215, blue: 0.23, alpha: 1.0).setFill()
        let half = tileSize / 2
        NSRect(x: 0, y: 0, width: half, height: half).fill()
        NSRect(x: half, y: half, width: half, height: half).fill()
        img.unlockFocus()
        return NSColor(patternImage: img)
    }()

    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set {
            super.needsDisplay = newValue
            if newValue {
                annotationOverlayView.needsDisplay = true
            }
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(document: EditorDocument) {
        self.document = document
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        setupGPULayers()

        document.$renderRevision
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.syncBaseImageLayerIfNeeded()
                self.syncInlineTextStyleIfNeeded()
                self.annotationOverlayView.needsDisplay = true
            }
            .store(in: &cancellables)

        document.$activeTool
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.commitInlineTextEditing()
                self.window?.invalidateCursorRects(for: self)
                self.annotationOverlayView.needsDisplay = true
            }
            .store(in: &cancellables)

        document.$zoomScale
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.layoutGPULayers()
                self.repositionInlineTextEditor()
                self.annotationOverlayView.needsDisplay = true
            }
            .store(in: &cancellables)

        document.$isAutoFit
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.layoutGPULayers()
                self.repositionInlineTextEditor()
                self.annotationOverlayView.needsDisplay = true
            }
            .store(in: &cancellables)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setupGPULayers()
        syncBaseImageLayerIfNeeded()
        layoutGPULayers()
    }

    private func setupGPULayers() {
        guard !didSetupGPULayers, let root = layer else { return }
        didSetupGPULayers = true
        root.isGeometryFlipped = true

        // 1. Hardware radial studio backdrop
        backdropGradientLayer.type = .radial
        backdropGradientLayer.colors = [
            CGColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0),
            CGColor(srgbRed: 0.085, green: 0.09, blue: 0.105, alpha: 1.0)
        ]
        backdropGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.44)
        backdropGradientLayer.endPoint = CGPoint(x: 1.15, y: 1.15)
        backdropGradientLayer.actions = ["bounds": NSNull(), "position": NSNull()]
        root.addSublayer(backdropGradientLayer)

        // 2. Hardware shadow behind the floating screenshot card
        cardShadowLayer.backgroundColor = CGColor(srgbRed: 0.09, green: 0.095, blue: 0.11, alpha: 1.0)
        cardShadowLayer.cornerRadius = 6
        cardShadowLayer.shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0)
        cardShadowLayer.shadowOpacity = 0.52
        cardShadowLayer.shadowRadius = 22
        cardShadowLayer.shadowOffset = CGSize(width: 0, height: 10)
        cardShadowLayer.actions = ["bounds": NSNull(), "position": NSNull(), "shadowPath": NSNull()]
        root.addSublayer(cardShadowLayer)

        // 3. Clipped screenshot card container
        cardClipLayer.cornerRadius = 6
        cardClipLayer.masksToBounds = true
        cardClipLayer.borderWidth = 1.0
        cardClipLayer.borderColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
        cardClipLayer.actions = ["bounds": NSNull(), "position": NSNull()]
        root.addSublayer(cardClipLayer)

        // 4. Optional checkerboard (shown only for transparent PNGs)
        checkerboardLayer.backgroundColor = Self.checkerboardColor.cgColor
        checkerboardLayer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        cardClipLayer.addSublayer(checkerboardLayer)

        // 5. GPU-textured base screenshot
        // Note: on a flipped NSView (isFlipped = true), CALayer.contents renders CGImage right-side-up
        // when contentsScale matches display scale and sublayer inherits flipped coordinate geometry cleanly.
        baseImageLayer.contentsGravity = .resize
        baseImageLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        baseImageLayer.magnificationFilter = .trilinear
        baseImageLayer.minificationFilter = .trilinear
        baseImageLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        cardClipLayer.addSublayer(baseImageLayer)

        // 6. Lightweight vector annotations & handles overlay NSView
        annotationOverlayView.autoresizingMask = [.width, .height]
        annotationOverlayView.onDraw = { [weak self] ctx in
            self?.drawVectorOverlay(in: ctx)
        }
        addSubview(annotationOverlayView)

        syncBaseImageLayerIfNeeded()
        layoutGPULayers()
    }

    private func syncBaseImageLayerIfNeeded() {
        let img = document.baseImage
        let id = ObjectIdentifier(img)
        if lastLoadedImageID != id {
            lastLoadedImageID = id
            baseImageLayer.contents = img
            let alphaInfo = img.alphaInfo
            let hasTransparency = alphaInfo != .none && alphaInfo != .noneSkipFirst && alphaInfo != .noneSkipLast
            checkerboardLayer.isHidden = !hasTransparency
            layoutGPULayers()
        }
    }

    private func layoutGPULayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropGradientLayer.frame = bounds
        let disp = imageDisplayRect
        cardShadowLayer.frame = disp
        cardShadowLayer.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: disp.size), cornerWidth: 6, cornerHeight: 6, transform: nil)
        cardClipLayer.frame = disp
        checkerboardLayer.frame = CGRect(origin: .zero, size: disp.size)
        baseImageLayer.frame = CGRect(origin: .zero, size: disp.size)
        annotationOverlayView.frame = bounds
        CATransaction.commit()
    }

    private func redrawVectors() {
        annotationOverlayView.needsDisplay = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        cancellables.removeAll()
    }

    // MARK: - Geometry & Coordinate Mapping

    private let topChromeInset: CGFloat = 62
    private let bottomChromeInset: CGFloat = 74
    private let sideChromeInset: CGFloat = 28

    private var effectiveScale: CGFloat {
        let imgSize = document.logicalSize
        guard imgSize.width > 0, imgSize.height > 0 else { return 1.0 }
        let availW = max(40, bounds.width - sideChromeInset * 2)
        let availH = max(40, bounds.height - topChromeInset - bottomChromeInset)

        if document.isAutoFit {
            let fit = min(availW / imgSize.width, availH / imgSize.height)
            return min(1.0, max(0.1, fit))
        } else {
            return max(0.15, min(6.0, document.zoomScale))
        }
    }

    private var imageDisplayRect: CGRect {
        let scale = effectiveScale
        let w = document.logicalSize.width * scale
        let h = document.logicalSize.height * scale
        let usableH = max(40, bounds.height - topChromeInset - bottomChromeInset)
        let x = floor((bounds.width - w) * 0.5)
        let y = floor(topChromeInset + (usableH - h) * 0.5)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func viewToImage(_ pt: CGPoint) -> CGPoint {
        let rect = imageDisplayRect
        let scale = effectiveScale
        return CGPoint(
            x: (pt.x - rect.minX) / scale,
            y: (pt.y - rect.minY) / scale
        )
    }

    private func imageToView(_ pt: CGPoint) -> CGPoint {
        let rect = imageDisplayRect
        let scale = effectiveScale
        return CGPoint(
            x: rect.minX + pt.x * scale,
            y: rect.minY + pt.y * scale
        )
    }

    private func imageRectToView(_ r: CGRect) -> CGRect {
        let rect = imageDisplayRect
        let scale = effectiveScale
        return CGRect(
            x: rect.minX + r.minX * scale,
            y: rect.minY + r.minY * scale,
            width: r.width * scale,
            height: r.height * scale
        )
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutGPULayers()
        repositionInlineTextEditor()
        redrawVectors()
    }

    // MARK: - Lightweight Vector-Only Drawing (Base image & studio gradient are GPU-cached!)

    override func draw(_ dirtyRect: NSRect) {
        // Nothing to draw in CPU on the root view — GPU layers handle backdrop & base image!
    }

    private func drawVectorOverlay(in ctx: CGContext) {
        let dispRect = imageDisplayRect
        let scale = effectiveScale
        let framePath = CGPath(roundedRect: dispRect, cornerWidth: 6, cornerHeight: 6, transform: nil)

        // Draw ONLY vector annotations & cached blur patches in image logical space
        ctx.saveGState()
        ctx.addPath(framePath)
        ctx.clip()
        ctx.translateBy(x: dispRect.minX, y: dispRect.minY)
        ctx.scaleBy(x: scale, y: scale)

        var renderedAnnotations = document.annotations
        if case .drawingNew(let draft) = interaction {
            renderedAnnotations.append(draft)
        }

        AnnotationRenderer.shared.draw(
            baseImage: document.baseImage,
            logicalSize: document.logicalSize,
            pixelScale: document.pixelScale,
            annotations: renderedAnnotations,
            editingAnnotationID: editingAnnotationID,
            skipBaseImage: true,
            in: ctx
        )
        ctx.restoreGState()

        // Selection handles in crisp screen-space pixels
        if document.activeTool != .crop,
           let selID = document.selectedAnnotationID,
           let selected = document.annotations.first(where: { $0.id == selID }) {
            drawSelectionOverlay(for: selected, in: ctx)
        }

        // Crop overlay
        if document.activeTool == .crop, let cropRect = document.pendingCropRect {
            drawCropOverlay(cropRect, in: ctx)
        }
    }

    private func drawSelectionOverlay(for annotation: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        let bbox = imageRectToView(AnnotationRenderer.boundingBox(for: annotation))

        // Subtle dashed bounding box for text/freehand/blur
        switch annotation.kind {
        case .text, .freehand, .blur:
            ctx.setStrokeColor(CGColor(srgbRed: 0.25, green: 0.62, blue: 1.0, alpha: 0.85))
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(bbox.insetBy(dx: -3, dy: -3))
            ctx.setLineDash(phase: 0, lengths: [])
        default:
            break
        }

        // Crisp circular control handles
        let handles = AnnotationRenderer.handles(for: annotation)
        for (handle, imgPt) in handles {
            let vp = imageToView(imgPt)
            let radius: CGFloat = (handle == .textPosition) ? 5.5 : 5.0
            let circle = CGRect(x: vp.x - radius, y: vp.y - radius, width: radius * 2, height: radius * 2)

            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fillEllipse(in: circle)

            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let borderColor = (handle == .textPosition)
                ? CGColor(srgbRed: 0.98, green: 0.56, blue: 0.12, alpha: 1.0)
                : CGColor(srgbRed: 0.12, green: 0.52, blue: 0.98, alpha: 1.0)
            ctx.setStrokeColor(borderColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: circle)
        }
        ctx.restoreGState()
    }

    private func drawCropOverlay(_ cropRectImg: CGRect, in ctx: CGContext) {
        let dispRect = imageDisplayRect
        let cropView = imageRectToView(cropRectImg.standardized)

        ctx.saveGState()
        // Dim everything outside the crop rectangle within the image area
        let dimPath = CGMutablePath()
        dimPath.addRect(dispRect)
        dimPath.addRect(cropView)
        ctx.addPath(dimPath)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.58))
        ctx.fillPath(using: .evenOdd)

        // Rule of thirds lines
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28))
        ctx.setLineWidth(0.75)
        for i in 1...2 {
            let frac = CGFloat(i) / 3.0
            let x = cropView.minX + cropView.width * frac
            ctx.move(to: CGPoint(x: x, y: cropView.minY))
            ctx.addLine(to: CGPoint(x: x, y: cropView.maxY))
            let y = cropView.minY + cropView.height * frac
            ctx.move(to: CGPoint(x: cropView.minX, y: y))
            ctx.addLine(to: CGPoint(x: cropView.maxX, y: y))
        }
        ctx.strokePath()

        // Crisp white border
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
        ctx.setLineWidth(1.5)
        ctx.stroke(cropView)

        // 8 handles
        for (_, pt) in cropHandlesInView(cropView) {
            let r = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(r)
            ctx.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.48, blue: 0.96, alpha: 1))
            ctx.setLineWidth(1.5)
            ctx.stroke(r)
        }

        // Dimensions badge (bottom-center of crop rect so it never collides with the top Apply/Cancel banner!)
        let pxW = Int(round(cropRectImg.width * document.pixelScale))
        let pxH = Int(round(cropRectImg.height * document.pixelScale))
        let label = "\(pxW) × \(pxH)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let pillRect = CGRect(
            x: cropView.midX - (textSize.width + 14) * 0.5,
            y: min(dispRect.maxY - 26, cropView.maxY + 8),
            width: textSize.width + 14,
            height: 20
        )
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.08, blue: 0.1, alpha: 0.85))
        ctx.addPath(pillPath)
        ctx.fillPath()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (label as NSString).draw(
            at: CGPoint(x: pillRect.minX + 7, y: pillRect.minY + 3),
            withAttributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()

        ctx.restoreGState()
    }

    private func cropHandlesInView(_ r: CGRect) -> [(CropHandle, CGPoint)] {
        [
            (.topLeft, CGPoint(x: r.minX, y: r.minY)),
            (.top, CGPoint(x: r.midX, y: r.minY)),
            (.topRight, CGPoint(x: r.maxX, y: r.minY)),
            (.right, CGPoint(x: r.maxX, y: r.midY)),
            (.bottomRight, CGPoint(x: r.maxX, y: r.maxY)),
            (.bottom, CGPoint(x: r.midX, y: r.maxY)),
            (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)),
            (.left, CGPoint(x: r.minX, y: r.midY))
        ]
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let viewPt = convert(event.locationInWindow, from: nil)
        let imgPt = viewToImage(viewPt)
        let scale = effectiveScale
        let tolImg = 10.0 / max(0.25, scale)

        // If currently typing inline text, commit first
        if inlineTextView != nil {
            commitInlineTextEditing()
            // If user clicked outside to commit text while in text mode, stop here so we don't instantly spawn a second box unintentionally
            if document.activeTool == .text {
                return
            }
        }

        // 1. Crop mode
        if document.activeTool == .crop {
            handleCropMouseDown(viewPt: viewPt, imgPt: imgPt)
            return
        }

        // 2. Check handle hit on currently selected annotation
        if let selID = document.selectedAnnotationID,
           let sel = document.annotations.first(where: { $0.id == selID }),
           let handle = AnnotationRenderer.hitTestHandle(point: imgPt, annotation: sel, tolerance: tolImg) {
            interaction = .draggingHandle(id: selID, handle: handle, original: sel, didMove: false)
            return
        }

        // 3. Double-click on text/callout to re-edit inline
        if event.clickCount == 2,
           let hit = AnnotationRenderer.hitTestTopmost(point: imgPt, in: document.annotations, tolerance: tolImg),
           hit.isTextual {
            document.selectAnnotation(id: hit.id)
            beginInlineTextEditing(for: hit)
            return
        }

        // 4. Single-click on existing annotation selects & allows dragging (Monosnap effortless feel!)
        if let hit = AnnotationRenderer.hitTestTopmost(point: imgPt, in: document.annotations, tolerance: tolImg) {
            document.selectAnnotation(id: hit.id)
            interaction = .movingAnnotation(id: hit.id, original: hit, startImgPt: imgPt, didMove: false)
            needsDisplay = true
            return
        }

        // 5. Empty canvas click
        if document.activeTool == .select {
            document.selectAnnotation(id: nil)
            interaction = .none
            needsDisplay = true
            return
        }

        // 6. Text tool: immediately create & open inline text editor at click point
        if document.activeTool == .text {
            let ann = Annotation(
                kind: .text(origin: Point2D(imgPt), text: ""),
                color: document.activeColor,
                size: document.activeSize
            )
            document.addAnnotation(ann, select: true)
            beginInlineTextEditing(for: ann)
            return
        }

        // 7. Start drawing a new annotation
        document.selectAnnotation(id: nil)
        let p = Point2D(imgPt)
        currentRectDragAnchor = p
        let draftKind: AnnotationKind
        switch document.activeTool {
        case .arrow:
            draftKind = .arrow(start: p, end: p)
        case .rectangle:
            draftKind = .rectangle(rect: Rect2D(from: p, to: p))
        case .line:
            draftKind = .line(start: p, end: p)
        case .ellipse:
            draftKind = .ellipse(rect: Rect2D(from: p, to: p))
        case .freehand:
            draftKind = .freehand(points: [p])
        case .callout:
            draftKind = .callout(start: p, end: p, text: "", textOrigin: p)
        case .blur:
            draftKind = .blur(rect: Rect2D(from: p, to: p), style: document.blurStyle)
        case .select, .text, .crop:
            return
        }

        let draft = Annotation(kind: draftKind, color: document.activeColor, size: document.activeSize)
        interaction = .drawingNew(draft)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        let imgPt = viewToImage(viewPt)
        let shift = event.modifierFlags.contains(.shift)

        switch interaction {
        case .none:
            return

        case .drawingNew(var draft):
            switch draft.kind {
            case .arrow(let start, _):
                let end = shift ? snapAngle45(from: start.cgPoint, to: imgPt) : imgPt
                draft.kind = .arrow(start: start, end: Point2D(end))

            case .line(let start, _):
                let end = shift ? snapAngle45(from: start.cgPoint, to: imgPt) : imgPt
                draft.kind = .line(start: start, end: Point2D(end))

            case .rectangle(let r):
                // Anchor is the initial drag point stored on start — recover anchor cleanly
                let anchor = dragAnchor(from: draft, fallback: Point2D(r.x, r.y))
                let end = shift ? snapSquare(from: anchor.cgPoint, to: imgPt) : imgPt
                draft.kind = .rectangle(rect: Rect2D(from: anchor, to: Point2D(end)))

            case .ellipse(let r):
                let anchor = dragAnchor(from: draft, fallback: Point2D(r.x, r.y))
                let end = shift ? snapSquare(from: anchor.cgPoint, to: imgPt) : imgPt
                draft.kind = .ellipse(rect: Rect2D(from: anchor, to: Point2D(end)))

            case .blur(let r, let style):
                let anchor = dragAnchor(from: draft, fallback: Point2D(r.x, r.y))
                let clampedEnd = clampToImage(imgPt)
                draft.kind = .blur(rect: Rect2D(from: anchor, to: Point2D(clampedEnd)), style: style)

            case .freehand(var pts):
                if let last = pts.last, hypot(imgPt.x - last.x, imgPt.y - last.y) >= 1.5 {
                    pts.append(Point2D(imgPt))
                    draft.kind = .freehand(points: pts)
                }

            case .callout(let start, _, let text, _):
                let end = shift ? snapAngle45(from: start.cgPoint, to: imgPt) : imgPt
                let textOrig = TaperedArrowGeometry.defaultCalloutTextOrigin(
                    start: start.cgPoint,
                    end: end,
                    fontSize: draft.fontSize
                )
                draft.kind = .callout(start: start, end: Point2D(end), text: text, textOrigin: Point2D(textOrig))

            case .text:
                break
            }
            interaction = .drawingNew(draft)
            needsDisplay = true

        case .movingAnnotation(let id, let original, let startImgPt, _):
            let dx = imgPt.x - startImgPt.x
            let dy = imgPt.y - startImgPt.y
            let moved = original.translated(dx: dx, dy: dy)
            mutateAnnotationInPlace(moved)
            interaction = .movingAnnotation(id: id, original: original, startImgPt: startImgPt, didMove: true)
            needsDisplay = true

        case .draggingHandle(let id, let handle, let original, _):
            let updated = applyHandleDrag(handle: handle, to: original, imgPt: imgPt, shift: shift)
            mutateAnnotationInPlace(updated)
            interaction = .draggingHandle(id: id, handle: handle, original: original, didMove: true)
            needsDisplay = true

        case .movingCrop(let original, let startImgPt):
            let dx = imgPt.x - startImgPt.x
            let dy = imgPt.y - startImgPt.y
            let maxX = max(0, document.logicalSize.width - original.width)
            let maxY = max(0, document.logicalSize.height - original.height)
            let nx = min(maxX, max(0, original.origin.x + dx))
            let ny = min(maxY, max(0, original.origin.y + dy))
            document.pendingCropRect = CGRect(x: nx, y: ny, width: original.width, height: original.height)
            needsDisplay = true

        case .resizingCrop(let edge, let original, let startImgPt):
            let dx = imgPt.x - startImgPt.x
            let dy = imgPt.y - startImgPt.y
            document.pendingCropRect = resizedCropRect(original: original, edge: edge, dx: dx, dy: dy)
            needsDisplay = true
        }
    }

    // Track exact start anchor for rectangle/ellipse/blur drags so dragging up-left works seamlessly
    private var currentRectDragAnchor: Point2D? = nil

    private func dragAnchor(from draft: Annotation, fallback: Point2D) -> Point2D {
        if let anchor = currentRectDragAnchor {
            return anchor
        }
        currentRectDragAnchor = fallback
        return fallback
    }

    override func mouseUp(with event: NSEvent) {
        currentRectDragAnchor = nil

        switch interaction {
        case .drawingNew(let draft):
            interaction = .none
            if isMeaningful(draft) {
                document.addAnnotation(draft, select: true)
                if case .callout = draft.kind {
                    beginInlineTextEditing(for: draft)
                }
            }
            needsDisplay = true

        case .movingAnnotation(_, let original, _, let didMove):
            interaction = .none
            if didMove {
                // Record the pre-drag snapshot into undo stack so Cmd+Z reverts the entire move cleanly!
                var preAnnotations = document.annotations
                if let idx = preAnnotations.firstIndex(where: { $0.id == original.id }) {
                    preAnnotations[idx] = original
                }
                let preSnap = EditorSnapshot(
                    baseImage: document.baseImage,
                    logicalSize: document.logicalSize,
                    pixelScale: document.pixelScale,
                    annotations: preAnnotations
                )
                document.pushUndoSnapshot(preSnap)
                document.bumpRevision()
            }

        case .draggingHandle(_, _, let original, let didMove):
            interaction = .none
            if didMove {
                var preAnnotations = document.annotations
                if let idx = preAnnotations.firstIndex(where: { $0.id == original.id }) {
                    preAnnotations[idx] = original
                }
                let preSnap = EditorSnapshot(
                    baseImage: document.baseImage,
                    logicalSize: document.logicalSize,
                    pixelScale: document.pixelScale,
                    annotations: preAnnotations
                )
                document.pushUndoSnapshot(preSnap)
                document.bumpRevision()
            }

        case .movingCrop, .resizingCrop:
            interaction = .none
            needsDisplay = true

        case .none:
            break
        }
    }

    private func mutateAnnotationInPlace(_ updated: Annotation) {
        if let idx = document.annotations.firstIndex(where: { $0.id == updated.id }) {
            document.annotations[idx] = updated
        }
    }

    private func isMeaningful(_ ann: Annotation) -> Bool {
        switch ann.kind {
        case .arrow(let s, let e), .line(let s, let e):
            return s.distance(to: e) >= 6
        case .callout(let s, let e, _, _):
            return s.distance(to: e) >= 8
        case .rectangle(let r), .ellipse(let r), .blur(let r, _):
            return r.width >= 5 || r.height >= 5
        case .freehand(let pts):
            return pts.count >= 2
        case .text(_, let text):
            return !text.isEmpty
        }
    }

    // MARK: - Handle & Crop Helpers

    private func applyHandleDrag(
        handle: ControlHandle,
        to original: Annotation,
        imgPt: CGPoint,
        shift: Bool
    ) -> Annotation {
        var updated = original
        switch original.kind {
        case .arrow(let s, let e):
            if handle == .startPoint {
                let ns = shift ? snapAngle45(from: e.cgPoint, to: imgPt) : imgPt
                updated.kind = .arrow(start: Point2D(ns), end: e)
            } else if handle == .endPoint {
                let ne = shift ? snapAngle45(from: s.cgPoint, to: imgPt) : imgPt
                updated.kind = .arrow(start: s, end: Point2D(ne))
            }

        case .line(let s, let e):
            if handle == .startPoint {
                let ns = shift ? snapAngle45(from: e.cgPoint, to: imgPt) : imgPt
                updated.kind = .line(start: Point2D(ns), end: e)
            } else if handle == .endPoint {
                let ne = shift ? snapAngle45(from: s.cgPoint, to: imgPt) : imgPt
                updated.kind = .line(start: s, end: Point2D(ne))
            }

        case .callout(let s, let e, let text, let textOrigin):
            switch handle {
            case .startPoint:
                let ns = shift ? snapAngle45(from: e.cgPoint, to: imgPt) : imgPt
                updated.kind = .callout(start: Point2D(ns), end: e, text: text, textOrigin: textOrigin)
            case .endPoint:
                let ne = shift ? snapAngle45(from: s.cgPoint, to: imgPt) : imgPt
                updated.kind = .callout(start: s, end: Point2D(ne), text: text, textOrigin: textOrigin)
            case .textPosition:
                updated.kind = .callout(start: s, end: e, text: text, textOrigin: Point2D(imgPt))
            default:
                break
            }

        case .rectangle(let r):
            let nr = resizeRect(r.cgRect, handle: handle, to: imgPt, keepSquare: shift)
            updated.kind = .rectangle(rect: Rect2D(nr))

        case .ellipse(let r):
            let nr = resizeRect(r.cgRect, handle: handle, to: imgPt, keepSquare: shift)
            updated.kind = .ellipse(rect: Rect2D(nr))

        case .blur(let r, let style):
            let nr = resizeRect(r.cgRect, handle: handle, to: clampToImage(imgPt), keepSquare: shift)
            updated.kind = .blur(rect: Rect2D(nr), style: style)

        case .freehand, .text:
            break
        }
        return updated
    }

    private func resizeRect(_ rect: CGRect, handle: ControlHandle, to pt: CGPoint, keepSquare: Bool) -> CGRect {
        let std = rect.standardized
        let anchor: CGPoint
        switch handle {
        case .topLeft: anchor = CGPoint(x: std.maxX, y: std.maxY)
        case .topRight: anchor = CGPoint(x: std.minX, y: std.maxY)
        case .bottomLeft: anchor = CGPoint(x: std.maxX, y: std.minY)
        case .bottomRight: anchor = CGPoint(x: std.minX, y: std.minY)
        default: return std
        }
        let target = keepSquare ? snapSquare(from: anchor, to: pt) : pt
        return CGRect(
            x: min(anchor.x, target.x),
            y: min(anchor.y, target.y),
            width: max(4, abs(target.x - anchor.x)),
            height: max(4, abs(target.y - anchor.y))
        )
    }

    private func handleCropMouseDown(viewPt: CGPoint, imgPt: CGPoint) {
        let currentCrop = document.pendingCropRect ?? CGRect(origin: .zero, size: document.logicalSize)
        let cropView = imageRectToView(currentCrop.standardized)

        for (edge, handlePt) in cropHandlesInView(cropView) {
            if hypot(viewPt.x - handlePt.x, viewPt.y - handlePt.y) <= 10 {
                interaction = .resizingCrop(edge: edge, original: currentCrop, startImgPt: imgPt)
                return
            }
        }
        if cropView.contains(viewPt) {
            interaction = .movingCrop(original: currentCrop, startImgPt: imgPt)
            return
        }
        // Drag new crop box from scratch
        let clamped = clampToImage(imgPt)
        let fresh = CGRect(origin: clamped, size: CGSize(width: 8, height: 8))
        document.pendingCropRect = fresh
        interaction = .resizingCrop(edge: .bottomRight, original: fresh, startImgPt: clamped)
        needsDisplay = true
    }

    private func resizedCropRect(original: CGRect, edge: CropHandle, dx: CGFloat, dy: CGFloat) -> CGRect {
        let maxW = document.logicalSize.width
        let maxH = document.logicalSize.height
        let minSize: CGFloat = 16

        var minX = original.minX
        var maxX = original.maxX
        var minY = original.minY
        var maxY = original.maxY

        switch edge {
        case .topLeft:
            minX = min(maxX - minSize, max(0, original.minX + dx))
            minY = min(maxY - minSize, max(0, original.minY + dy))
        case .top:
            minY = min(maxY - minSize, max(0, original.minY + dy))
        case .topRight:
            maxX = max(minX + minSize, min(maxW, original.maxX + dx))
            minY = min(maxY - minSize, max(0, original.minY + dy))
        case .right:
            maxX = max(minX + minSize, min(maxW, original.maxX + dx))
        case .bottomRight:
            maxX = max(minX + minSize, min(maxW, original.maxX + dx))
            maxY = max(minY + minSize, min(maxH, original.maxY + dy))
        case .bottom:
            maxY = max(minY + minSize, min(maxH, original.maxY + dy))
        case .bottomLeft:
            minX = min(maxX - minSize, max(0, original.minX + dx))
            maxY = max(minY + minSize, min(maxH, original.maxY + dy))
        case .left:
            minX = min(maxX - minSize, max(0, original.minX + dx))
        }

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func snapAngle45(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0.5 else { return b }
        let angle = atan2(dy, dx)
        let snapped = round(angle / (.pi / 4.0)) * (.pi / 4.0)
        return CGPoint(x: a.x + cos(snapped) * len, y: a.y + sin(snapped) * len)
    }

    private func snapSquare(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let side = max(abs(dx), abs(dy))
        return CGPoint(
            x: a.x + (dx >= 0 ? side : -side),
            y: a.y + (dy >= 0 ? side : -side)
        )
    }

    private func clampToImage(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: min(document.logicalSize.width, max(0, pt.x)),
            y: min(document.logicalSize.height, max(0, pt.y))
        )
    }

    // MARK: - Inline Text Editing

    var isEditingText: Bool {
        inlineTextView != nil
    }

    private func beginInlineTextEditing(for annotation: Annotation) {
        commitInlineTextEditing()
        editingAnnotationID = annotation.id

        let existingText: String
        switch annotation.kind {
        case .text(_, let t): existingText = t
        case .callout(_, _, let t, _): existingText = t
        default: return
        }

        let container = NSView()
        container.wantsLayer = true
        let isLightText = annotation.color.luminance > 0.75
        container.layer?.backgroundColor = isLightText
            ? NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 0.86).cgColor
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92).cgColor
        container.layer?.cornerRadius = 6
        container.layer?.borderWidth = 1.5
        container.layer?.borderColor = NSColor(srgbRed: 0.20, green: 0.56, blue: 0.98, alpha: 0.95).cgColor

        let tv = InlineAnnotationTextView()
        tv.delegate = self
        tv.isRichText = false
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: 1400, height: 1400)
        tv.textContainerInset = NSSize(width: 4, height: 3)
        tv.font = AnnotationRenderer.textFont(size: annotation.fontSize * effectiveScale)
        tv.textColor = annotation.color.nsColor
        tv.insertionPointColor = isLightText ? NSColor.white : NSColor.black
        tv.string = existingText
        tv.onCommit = { [weak self] in
            self?.commitInlineTextEditing()
        }
        tv.onCancel = { [weak self] in
            self?.commitInlineTextEditing()
        }

        container.addSubview(tv)
        addSubview(container)
        self.inlineTextContainer = container
        self.inlineTextView = tv

        repositionInlineTextEditor()
        window?.makeFirstResponder(tv)
        tv.selectAll(nil)
        needsDisplay = true
    }

    private func syncInlineTextStyleIfNeeded() {
        guard let tv = inlineTextView,
              let editID = editingAnnotationID,
              let ann = document.annotations.first(where: { $0.id == editID }) else { return }
        tv.font = AnnotationRenderer.textFont(size: ann.fontSize * effectiveScale)
        tv.textColor = ann.color.nsColor
        repositionInlineTextEditor()
    }

    private func repositionInlineTextEditor() {
        guard let container = inlineTextContainer,
              let tv = inlineTextView,
              let editID = editingAnnotationID,
              let ann = document.annotations.first(where: { $0.id == editID }) else { return }

        let scale = effectiveScale
        let font = AnnotationRenderer.textFont(size: ann.fontSize * scale)
        tv.font = font

        let currentStr = tv.string.isEmpty ? "Type…" : tv.string
        let measured = AnnotationRenderer.measureText(currentStr, fontSize: ann.fontSize)
        let boxW = max(90, measured.width * scale + 18)
        let boxH = max(32, measured.height * scale + 10)

        let frame: CGRect
        switch ann.kind {
        case .text(let origin, _):
            let vp = imageToView(origin.cgPoint)
            frame = CGRect(x: vp.x, y: vp.y, width: boxW, height: boxH)
        case .callout(_, _, _, let textOrigin):
            let vp = imageToView(textOrigin.cgPoint)
            frame = CGRect(x: vp.x - boxW * 0.5, y: vp.y - boxH * 0.5, width: boxW, height: boxH)
        default:
            return
        }

        // Keep inline box inside visible canvas bounds
        let clampedX = min(max(6, frame.minX), max(6, bounds.width - boxW - 6))
        let clampedY = min(max(6, frame.minY), max(6, bounds.height - boxH - 6))
        container.frame = CGRect(x: clampedX, y: clampedY, width: boxW, height: boxH)
        tv.frame = container.bounds
    }

    func textDidChange(_ notification: Notification) {
        repositionInlineTextEditor()
    }

    func commitInlineTextEditing() {
        guard let tv = inlineTextView, let editID = editingAnnotationID else { return }
        let finalText = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)

        inlineTextContainer?.removeFromSuperview()
        inlineTextContainer = nil
        inlineTextView = nil
        editingAnnotationID = nil

        if let idx = document.annotations.firstIndex(where: { $0.id == editID }) {
            var ann = document.annotations[idx]
            switch ann.kind {
            case .text(let origin, _):
                if finalText.isEmpty {
                    document.annotations.remove(at: idx)
                    if document.selectedAnnotationID == editID {
                        document.selectedAnnotationID = nil
                    }
                } else {
                    ann.kind = .text(origin: origin, text: finalText)
                    document.annotations[idx] = ann
                }
            case .callout(let s, let e, _, let textOrigin):
                ann.kind = .callout(start: s, end: e, text: finalText, textOrigin: textOrigin)
                document.annotations[idx] = ann
            default:
                break
            }
            document.bumpRevision()
        }

        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    // MARK: - Keyboard Shortcuts (Canvas level)

    override func keyDown(with event: NSEvent) {
        // Ignore if modifier keys (Cmd/Ctrl/Opt) are held — let menu commands handle them
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if !mods.isEmpty {
            super.keyDown(with: event)
            return
        }

        // Key codes
        switch event.keyCode {
        case 51, 117: // Delete / Forward Delete
            if document.selectedAnnotationID != nil {
                document.deleteSelectedAnnotation()
                return
            }
        case 53: // Escape
            if document.activeTool == .crop {
                document.cancelCrop()
                return
            }
            if document.selectedAnnotationID != nil {
                document.selectAnnotation(id: nil)
                return
            }
        case 36, 76: // Return / Enter
            if document.activeTool == .crop, let r = document.pendingCropRect {
                document.applyCrop(r)
                return
            }
        case 123: // Left arrow
            nudgeSelected(dx: event.modifierFlags.contains(.shift) ? -10 : -1, dy: 0)
            return
        case 124: // Right arrow
            nudgeSelected(dx: event.modifierFlags.contains(.shift) ? 10 : 1, dy: 0)
            return
        case 125: // Down arrow
            nudgeSelected(dx: 0, dy: event.modifierFlags.contains(.shift) ? 10 : 1)
            return
        case 126: // Up arrow
            nudgeSelected(dx: 0, dy: event.modifierFlags.contains(.shift) ? -10 : -1)
            return
        default:
            break
        }

        // Single-key tool switching
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else {
            super.keyDown(with: event)
            return
        }
        switch chars {
        case "v": document.activeTool = .select
        case "a", "1": document.activeTool = .arrow
        case "r", "2": document.activeTool = .rectangle
        case "l", "3": document.activeTool = .line
        case "o", "4": document.activeTool = .ellipse
        case "p", "5": document.activeTool = .freehand
        case "t", "6": document.activeTool = .text
        case "c", "7": document.activeTool = .callout
        case "b", "8": document.activeTool = .blur
        case "k", "9": document.activeTool = .crop
        default:
            super.keyDown(with: event)
        }
    }

    private func nudgeSelected(dx: CGFloat, dy: CGFloat) {
        guard let id = document.selectedAnnotationID,
              let ann = document.annotations.first(where: { $0.id == id }) else { return }
        document.updateAnnotation(ann.translated(dx: dx, dy: dy), recordUndo: true)
    }

    // MARK: - Pinch to Zoom

    override func magnify(with event: NSEvent) {
        let base = effectiveScale
        document.isAutoFit = false
        document.zoomScale = max(0.2, min(5.0, base * (1.0 + event.magnification)))
    }

    // MARK: - Cursor

    override func resetCursorRects() {
        switch document.activeTool {
        case .select:
            addCursorRect(bounds, cursor: .arrow)
        case .text:
            addCursorRect(bounds, cursor: .iBeam)
        default:
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    // MARK: - Drag & Drop Image Files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return imageURLFromDragging(sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = imageURLFromDragging(sender) else { return false }
        onOpenDroppedImage?(url)
        return true
    }

    private func imageURLFromDragging(_ info: NSDraggingInfo) -> URL? {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else { return nil }
        let exts: Set<String> = ["png", "jpg", "jpeg", "tiff", "tif", "heic", "webp", "bmp", "gif"]
        return urls.first(where: { exts.contains($0.pathExtension.lowercased()) })
    }
}

/// Transparent vector overlay view hosted above the GPU-cached screenshot layer.
private final class AnnotationVectorOverlayView: NSView {
    var onDraw: ((CGContext) -> Void)?
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil // All mouse events flow directly to AnnotationCanvasView!
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        onDraw?(ctx)
    }
}

/// Custom lightweight NSTextView where Return commits, Shift+Return inserts newline, Esc commits/dismisses.
final class InlineAnnotationTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Esc
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        // Return / Enter without Shift commits immediately (Shift+Enter adds line break)
        if (event.keyCode == 36 || event.keyCode == 76) && !event.modifierFlags.contains(.shift) {
            onCommit?()
            return
        }
        // Cmd+Enter commits
        if (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.contains(.command) {
            onCommit?()
            return
        }
        super.keyDown(with: event)
    }
}

struct AnnotationCanvasRepresentable: NSViewRepresentable {
    let document: EditorDocument
    let onOpenDroppedImage: (URL) -> Void
    let onCanvasReady: (AnnotationCanvasView) -> Void

    func makeNSView(context: Context) -> AnnotationCanvasView {
        let view = AnnotationCanvasView(document: document)
        view.onOpenDroppedImage = onOpenDroppedImage
        onCanvasReady(view)
        return view
    }

    func updateNSView(_ nsView: AnnotationCanvasView, context: Context) {
        // Redraws are driven directly by Combine subscriptions on document.$renderRevision / tool / zoom
        // so unrelated SwiftUI updates (typing filename, HUD toasts) never repaint the canvas.
    }
}
